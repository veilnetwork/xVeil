import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/state/volunteer_session.dart';
import 'package:xveil/data/node/veil_library.dart';
import 'package:xveil/data/node/volunteer_relay.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/domain/chat.dart';

import 'support/isolated_chat.dart';

Future<void> until(String reason, Future<bool> Function() check) async {
  final clock = Stopwatch()..start();
  while (clock.elapsed < const Duration(seconds: 35)) {
    if (await check()) return;
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }
  fail(reason);
}

void main() {
  final path = Platform.environment['VEIL_FFI_DYLIB'];
  final hv = Platform.environment['HIDDEN_VOLUME_FFI_DYLIB'];
  final bridge = Platform.environment['XV_YGG_BRIDGE'];
  final volunteerPort = bridge == null
      ? 0
      : int.parse(Platform.environment['XV_YGG_PORT']!);
  BootstrapInvite viaBridge(BootstrapInvite invite) => bridge == null
      ? invite
      : BootstrapInvite(
          publicKey: invite.publicKey,
          nonce: invite.nonce,
          algo: invite.algo,
          transport: 'tcp://[::1]:${int.parse(bridge)}',
        );
  test('no relay without consent or with unsafe bounds', () async {
    Future<VolunteerRelay> attempt({
      bool consent = true,
      int seconds = 60,
      InternetAddress? address,
    }) => VolunteerRelay.start(
      parent: Directory.systemTemp,
      address: address ?? InternetAddress.loopbackIPv4,
      port: 9000,
      seconds: seconds,
      permitted: () => consent,
    );
    await expectLater(attempt(consent: false), throwsStateError);
    await expectLater(attempt(seconds: 0), throwsRangeError);
    await expectLater(attempt(seconds: 901), throwsRangeError);
    await expectLater(
      attempt(address: InternetAddress.anyIPv6),
      throwsArgumentError,
    );
  });
  test(
    'expiry releases the listener and removes the working directory',
    () async {
      final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(path!));
      final parent = await Directory.systemTemp.createTemp('xv-lease-');
      addTearDown(() => parent.delete(recursive: true));
      final address = InternetAddress.loopbackIPv6;
      final socket = await ServerSocket.bind(address, 0);
      final port = socket.port;
      await socket.close();
      final lease = await VolunteerRelay.startFixture(
        parent: parent,
        port: port,
        seconds: 3,
        lib: lib,
        permitted: () => true,
        identity: await File(
          'test/native/fixtures/ratchet_state_identity_2.toml',
        ).readAsString(),
      );
      addTearDown(lease.stop);
      expect(await parent.list().isEmpty, isFalse);
      await expectLater(
        ServerSocket.bind(address, port),
        throwsA(isA<SocketException>()),
      );
      await until('lease did not expire', () => parent.list().isEmpty);
      await lease.stop();
      final again = await ServerSocket.bind(address, port);
      await again.close();
    },
    skip: path == null,
  );
  test(
    'single volunteer carries pending chat and receipt after isolation',
    () async {
      final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(path!));
      final stand = IsolatedChatStand(lib, ['201::1', '201::2']);
      final a = await stand.start(0);
      final b = await stand.start(1);
      final alice = a.invite.nodeId, bob = b.invite.nodeId;
      final left = await stand.chat(a.client, a.path, b.invite);
      final right = await stand.chat(b.client, b.path, a.invite);
      await left.service.sendText(bob, 'queued before volunteer');
      final sent = (await left.store.loadMessages(bob.hex)).single;
      expect(sent.status, isNot(MessageStatus.delivered));
      expect(await right.store.loadMessages(alice.hex), isEmpty);
      final address = InternetAddress.loopbackIPv6;
      final socket = await ServerSocket.bind(address, volunteerPort);
      final port = socket.port;
      await socket.close();
      final workspace = await Directory.systemTemp.createTemp('xv-v-');
      addTearDown(() => workspace.delete(recursive: true));
      var permitted = true;
      final relay = Platform.environment['XVEIL_VOLUNTEER_FRESH'] == '1'
          ? await VolunteerRelay.start(
              parent: workspace,
              address: address,
              port: port,
              seconds: 90,
              permitted: () => permitted,
              lib: lib,
            )
          : await VolunteerRelay.startFixture(
              parent: workspace,
              port: port,
              seconds: 90,
              lib: lib,
              permitted: () => permitted,
              identity: await File(
                'test/native/fixtures/ratchet_state_identity_2.toml',
              ).readAsString(),
            );
      addTearDown(relay.stop);
      // A must reach the volunteer over the bridge when enabled. B is
      // on the volunteer's side. Neither client learns a direct invite.
      final invite = relay.invite;
      final remote = viaBridge(invite);
      for (final (node, target) in [(a, remote), (b, invite)]) {
        await node.client.joinInvite(target.toUri());
        await until(
          'volunteer offline',
          () async => (await node.client.peers()).any(
            (p) =>
                p.nodeId == relay.invite.nodeId &&
                p.state == PeerState.active &&
                p.relayCapable == true,
          ),
        );
      }
      await left.service.reconcileOnConnect();
      await until(
        'message not delivered',
        () async =>
            (await right.store.loadMessageById(alice.hex, sent.id))?.body ==
            sent.body,
      );
      await until(
        'receipt not delivered',
        () async =>
            (await left.store.loadMessageById(bob.hex, sent.id))?.status ==
            MessageStatus.delivered,
      );
      await right.service.sendText(alice, 'reply via volunteer');
      final reply = (await right.store.loadMessages(
        alice.hex,
      )).singleWhere((m) => m.id != sent.id);
      await until(
        'reply missing',
        () async =>
            (await left.store.loadMessageById(bob.hex, reply.id))?.body ==
            reply.body,
      );
      await until(
        'reply receipt missing',
        () async =>
            (await right.store.loadMessageById(alice.hex, reply.id))?.status ==
            MessageStatus.delivered,
      );
      for (final node in [a, b]) {
        expect(
          (await node.client.peers())
              .where((p) => p.state == PeerState.active)
              .map((p) => p.nodeId),
          [relay.invite.nodeId],
        );
      }
      permitted = false;
      await until(
        'relay did not stop on withdrawal',
        () => workspace.list().isEmpty,
      );
      await relay.stop();
      expect(await workspace.list().isEmpty, isTrue);
      final check = await ServerSocket.bind(address, port);
      await check.close();
      for (final (store, peer) in [(left.store, bob), (right.store, alice)]) {
        expect(
          (await store.loadMessages(peer.hex)).map((m) => m.id),
          unorderedEquals([sent.id, reply.id]),
        );
      }
    },
    skip: path == null || hv == null,
    timeout: const Timeout(Duration(minutes: 12)),
  );
  test(
    'live pinned relay returns and replaces a volunteer without duplicate chat',
    () async {
      final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(path!));
      final stand = IsolatedChatStand(lib, ['201::1', '201::2', '201::3']);
      final a = await stand.start(0);
      final b = await stand.start(1);
      final original = await stand.start(2, regularRelay: true);
      final pin = BootstrapPeerCfg(
        transport: 'tcp://[::1]:${original.port}',
        publicKey: base64.encode(original.invite.publicKey),
        nonce: base64.encode(original.invite.nonce),
      );
      final stacks = [
        for (final node in [a, b])
          RealVeilStack.overParts(
            controller: StaticNodeController(
              const NodeStatus(phase: NodePhase.connected),
            ),
            transport: node.client,
            myInvite: node.invite,
            registeredSeeds: [pin],
            joinEndpoint: node.client.joinP2PEndpoint,
          ),
      ];
      Future<void> restore() async {
        for (final stack in stacks) {
          expect(await stack.redialSeeds(), 1);
          await until(
            'pinned relay unavailable',
            () async => await stack.onlineRegularRelay() == pin,
          );
        }
      }

      Future<void> only(BootstrapInvite? peer) async {
        for (final stack in stacks) {
          await until('unexpected active peer set', () async {
            final live = (await stack.transport.peers()).where(
              (p) => p.isActive,
            );
            return peer == null
                ? live.isEmpty
                : live.length == 1 &&
                      live.single.nodeId == peer.nodeId &&
                      live.single.relayCapable == true;
          });
        }
      }

      final alice = a.invite.nodeId, bob = b.invite.nodeId;
      final left = await stand.chat(a.client, a.path, b.invite);
      final right = await stand.chat(b.client, b.path, a.invite);
      final ids = <String>[];
      Future<void> exchange(
        String body, {
        bool reply = false,
        Future<void> Function()? connect,
      }) async {
        final sender = reply ? right : left, receiver = reply ? left : right;
        final from = reply ? bob : alice, to = reply ? alice : bob;
        await sender.service.sendText(to, body);
        final msg = (await sender.store.loadMessages(
          to.hex,
        )).singleWhere((m) => m.body == body);
        ids.add(msg.id);
        if (connect != null) {
          expect(msg.status, isNot(MessageStatus.delivered));
          expect(
            await receiver.store.loadMessageById(from.hex, msg.id),
            isNull,
          );
          await connect();
          await sender.service.reconcileOnConnect();
        }
        await until(
          'missing $body',
          () async =>
              (await receiver.store.loadMessageById(from.hex, msg.id))?.body ==
              body,
        );
        await until(
          'no receipt for $body',
          () async =>
              (await sender.store.loadMessageById(to.hex, msg.id))?.status ==
              MessageStatus.delivered,
        );
      }

      await restore();
      await only(original.invite);
      await exchange('before outage');
      await original.stop();
      await only(null);

      final parent = await Directory.systemTemp.createTemp('xv-transition-');
      addTearDown(() => parent.delete(recursive: true));
      final host = VolunteerSession(
        power: () async => true,
        regular: stacks.first.onlineRegularRelay,
        join: stacks.first.joinVolunteer,
        delay: Duration.zero,
        boot: (address, permitted) async {
          final reservation = await ServerSocket.bind(address, volunteerPort);
          final port = reservation.port;
          await reservation.close();
          return VolunteerRelay.startFixture(
            parent: parent,
            port: port,
            seconds: 150,
            lib: lib,
            permitted: permitted,
            identity: await File(
              'test/native/fixtures/public_discovery_identity_0.toml',
            ).readAsString(),
          );
        },
      );
      addTearDown(() async {
        await host.stop();
        host.dispose();
      });
      await exchange(
        'queued in outage',
        reply: true,
        connect: () async {
          await host.start(InternetAddress.loopbackIPv6, handover: true);
          expect(host.phase, VolunteerPhase.running);
          final invite = host.invite!;
          await stacks.first.joinVolunteer(viaBridge(invite));
          await stacks.last.joinVolunteer(invite);
          await only(invite);
          expect(await stacks.first.onlineRegularRelay(), isNull);
        },
      );

      final volunteerId = host.invite!.nodeId;
      final restored = await stand.start(
        2,
        regularRelay: true,
        listenPort: original.port,
      );
      expect(restored.invite.nodeId, original.invite.nodeId);
      await restore();
      await until(
        'recovery not detected',
        () async => host.phase == VolunteerPhase.returning,
      );
      expect(host.invite, isNull);
      await until(
        'handover link missing',
        () async => (await restored.client.peers()).any(
          (peer) => peer.isActive && peer.nodeId == volunteerId,
        ),
      );
      await exchange('during overlap');
      expect(host.phase, VolunteerPhase.returning);
      await until(
        'volunteer still running',
        () async => host.phase == VolunteerPhase.restored,
      );
      expect(await parent.list().isEmpty, isTrue);
      await only(restored.invite);
      await exchange('after recovery', reply: true);
      await left.service.reconcileOnConnect();
      await right.service.reconcileOnConnect();
      await exchange('after reconcile');
      await left.close();
      await right.close();
      for (final (node, peer) in [(a, b.invite), (b, a.invite)]) {
        final reopened = await stand.chat(
          node.client,
          node.path,
          peer,
          reopen: true,
        );
        expect(
          (await reopened.store.loadMessages(peer.nodeId.hex)).map((m) => m.id),
          unorderedEquals(ids),
        );
        await reopened.close();
      }
    },
    skip: path == null || hv == null,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
