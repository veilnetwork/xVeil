import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/state/group_service.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/state/volunteer_session.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/data/node/veil_library.dart';
import 'package:xveil/data/node/volunteer_relay.dart';
import 'package:xveil/data/node/volunteer_offer.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/domain/chat.dart';

import 'support/isolated_chat.dart';
import 'support/stand_gate.dart';

Future<void> until(
  String reason,
  Future<bool> Function() check, {
  Duration timeout = const Duration(seconds: 35),
}) async {
  final clock = Stopwatch()..start();
  while (clock.elapsed < timeout) {
    if (await check()) return;
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }
  fail(reason);
}

void main() {
  final path = Platform.environment['VEIL_FFI_DYLIB'];
  final hv = Platform.environment['HIDDEN_VOLUME_FFI_DYLIB'];
  final env = Platform.environment;
  final lan = env['XV_ANDROID_LAN'];
  final nat = env['XV_NAT_RELAY_PORT'];
  final bridge =
      env['XV_ANDROID_BRIDGE'] ?? env['XV_NAT_A'] ?? env['XV_YGG_BRIDGE'];
  final volunteerPort = bridge == null
      ? 0
      : int.parse(env['XV_ANDROID_PORT'] ?? nat ?? env['XV_YGG_PORT']!);
  BootstrapInvite viaBridge(BootstrapInvite invite, {bool second = false}) {
    final port = second ? (nat == null ? null : env['XV_NAT_B']!) : bridge;
    if (port == null) return invite;
    return BootstrapInvite(
      publicKey: invite.publicKey,
      nonce: invite.nonce,
      algo: invite.algo,
      transport: 'tcp://[::1]:${int.parse(port)}',
    );
  }

  test(
    'first contact survives isolation, early relay loss and cold restart',
    () async {
      final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(path!));
      final stand = IsolatedChatStand(lib, ['201::1', '201::2']);
      var a = await stand.start(0);
      var b = await stand.start(1);
      final alice = a.invite.nodeId, bob = b.invite.nodeId;
      final paths = (a.path, b.path);
      // No preaccepted contact, route, checkpoint or app history on either side.
      var left = await stand.chatWithId(a.client, paths.$1, null);
      var right = await stand.chatWithId(b.client, paths.$2, null);
      expect(await left.store.getContact(bob), isNull);
      expect(await right.store.getContact(alice), isNull);
      expect(await left.store.loadMessages(bob.hex), isEmpty);
      expect(await right.store.loadMessages(alice.hex), isEmpty);
      for (final node in [a, b]) {
        expect(await node.client.peers(), isEmpty);
      }
      const greeting = 'first greeting without a route';
      expect(
        await left.service.submitContactRequest(bob, greeting),
        ContactRequestSubmission.queued,
      );
      final sent = (await left.store.loadMessages(bob.hex)).single;
      final original = (await left.store.pendingOutboxFrames()).singleWhere(
        (f) => f.frameId == 'request:${sent.id}',
      );
      final request = (await left.store.getContact(bob))!.outgoingRequestId;
      expect(request, isNotNull);
      Future<void> isolated() async {
        final pending = await left.store.getContact(bob);
        expect(pending?.status, ContactStatus.pendingOutgoing);
        expect(pending?.outgoingRequestId, request);
        expect(await left.store.containsOutboxFrame(original), isTrue);
        final stored = (await left.store.loadMessages(bob.hex)).single;
        expect(stored.id, sent.id);
        expect(stored.status, isNot(MessageStatus.delivered));
        expect(await right.store.getContact(alice), isNull);
        expect(await right.store.loadMessages(alice.hex), isEmpty);
      }

      await isolated();
      final workspace = await Directory.systemTemp.createTemp('xv-first-');
      addTearDown(() => workspace.delete(recursive: true));
      Future<VolunteerRelay> boot(String fixture) async {
        final listener = await ServerSocket.bind(
          InternetAddress.loopbackIPv6,
          0,
        );
        final port = listener.port;
        await listener.close();
        final relay = await VolunteerRelay.startFixture(
          parent: workspace,
          port: port,
          seconds: 150,
          identity: await File(
            'test/native/fixtures/$fixture.toml',
          ).readAsString(),
          permitted: () => true,
          lib: lib,
        );
        addTearDown(relay.stop);
        return relay;
      }

      final first = await boot('ratchet_state_identity_2');
      await a.client.joinP2PEndpoint(first.invite.toUri());
      await until(
        'first relay was not reached',
        () async => await first.reachableOffer(owner: bob) != null,
      );
      expect(await first.reachableOffer(owner: alice), isNull);
      final stale = (await first.reachableOffer(owner: bob))!;
      await left.service.reconcileOnConnect();
      expect(await b.client.peers(), isEmpty);
      await isolated();
      await first.stop();
      expect(stale.current, isTrue);
      expect(await first.reachableOffer(owner: bob), isNull);
      await left.close();
      await right.close();
      await a.stop();
      await b.stop();
      a = await stand.start(0);
      b = await stand.start(1);
      expect(a.invite.nodeId, alice);
      expect(b.invite.nodeId, bob);
      left = await stand.chatWithId(a.client, paths.$1, null, reopen: true);
      right = await stand.chatWithId(b.client, paths.$2, null, reopen: true);
      await isolated();
      // Registration of an unexpired offer can succeed after its owner
      // stopped. Only an authenticated session can drive recovery.
      expect(stale.current, isTrue);
      final observations = <int>[];
      final changes = a.client.sessionCount().listen(observations.add);
      addTearDown(changes.cancel);
      await until(
        'missing initial offline state',
        () async => observations.lastOrNull == 0,
      );
      await a.client.joinP2PEndpoint(stale.uri);
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(observations, everyElement(0));
      expect((await a.client.peers()).where((peer) => peer.isActive), isEmpty);
      await isolated();
      final shared = await boot('public_discovery_identity_0');
      expect(shared.invite.nodeId, isNot(first.invite.nodeId));
      for (final node in [b, a]) {
        await node.client.joinP2PEndpoint(shared.invite.toUri());
        await until(
          'common relay unavailable',
          () async => (await node.client.peers()).any(
            (p) =>
                p.state == PeerState.active &&
                p.nodeId == shared.invite.nodeId &&
                p.relayCapable == true,
          ),
        );
      }
      await until(
        'missing reconnect event',
        () async => observations.lastOrNull == 1,
      );
      await changes.cancel();
      // Leave recovery to the ordinary retry loop. No manual resend or
      // explicit flush after joining the second relay.
      await until(
        'request did not reach new profile',
        () async =>
            (await right.store.getContact(alice))?.status ==
            ContactStatus.pendingIncoming,
      );
      await until(
        'greeting missing',
        () async =>
            (await right.store.loadMessageById(alice.hex, sent.id))?.body ==
            greeting,
      );
      await right.service.acceptContact(alice);
      await until(
        'acceptance not returned',
        () async =>
            (await left.store.getContact(bob))?.status ==
            ContactStatus.accepted,
      );
      await until(
        'request remained queued after acceptance',
        () async => !await left.store.containsOutboxFrame(original),
      );
      await until(
        'greeting not acknowledged',
        () async =>
            (await left.store.loadMessageById(bob.hex, sent.id))?.status ==
            MessageStatus.delivered,
      );
      await right.service.sendText(alice, 'first reply');
      final reply = (await right.store.loadMessages(
        alice.hex,
      )).singleWhere((m) => m.body == 'first reply');
      await until(
        'reply missing',
        () async =>
            (await left.store.loadMessageById(bob.hex, reply.id))?.body ==
            reply.body,
      );
      await until(
        'reply not acknowledged',
        () async =>
            (await right.store.loadMessageById(alice.hex, reply.id))?.status ==
            MessageStatus.delivered,
      );
      await left.service.reconcileOnConnect();
      await right.service.reconcileOnConnect();
      for (final node in [a, b]) {
        expect(
          (await node.client.peers())
              .where((p) => p.state == PeerState.active)
              .map((p) => p.nodeId),
          [shared.invite.nodeId],
        );
      }
      await left.close();
      await right.close();
      await shared.stop();
      left = await stand.chatWithId(a.client, paths.$1, null, reopen: true);
      right = await stand.chatWithId(b.client, paths.$2, null, reopen: true);
      for (final (store, peer) in [(left.store, bob), (right.store, alice)]) {
        expect((await store.getContact(peer))?.status, ContactStatus.accepted);
        expect(
          (await store.loadMessages(peer.hex)).map((m) => m.id),
          unorderedEquals([sent.id, reply.id]),
        );
      }
    },
    skip: path == null || hv == null,
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test('signed offers require a usable address and a live session', () async {
    final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(path!));
    final identity = await File(
      'test/native/fixtures/ratchet_state_identity_2.toml',
    ).readAsString();
    final key = EmbeddedNode.signMessage(
      identity,
      utf8.encode('fixture'),
      lib: lib,
    ).publicKey;
    VolunteerOffer offer(String host) => VolunteerOffer.issue(
      identity,
      BootstrapInvite(
        publicKey: key,
        nonce: utf8.encode('test'),
        transport: 'tcp://$host:4578',
      ),
      const Duration(seconds: 60),
      lib,
    );
    final safe = offer('192.0.2.1');
    expect(safe.validAt(safe.issued), isTrue);
    expect(safe.validAt(safe.expires - 1), isTrue);
    expect(safe.validAt(safe.expires), isFalse);
    expect(VolunteerOffer.verify(' ${safe.wire}', lib: lib), isNull);
    var joined = 0;
    var checked = 0;
    final session = VolunteerSession(
      power: () async => true,
      regular: () async => null,
      boot: (_, _) => throw StateError('unexpected boot'),
      delay: Duration.zero,
      join: (target) async {
        expect(target.toUri(), safe.uri);
        joined++;
      },
      confirmed: (target) async {
        expect(target.toUri(), safe.uri);
        return ++checked == 2;
      },
    );
    await expectLater(session.joinOffer(offer('127.0.0.1')), throwsStateError);
    expect(joined, 0);
    expect(await session.joinOffer(safe), isTrue);
    expect(checked, 2);
    session.dispose();
    await expectLater(session.joinOffer(safe), throwsStateError);
    expect(joined, 1);
  }, skip: path == null);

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
      final prepare = env['XVEIL_VOLUNTEER_PREPARE'] == '1';
      final elapsed = Stopwatch()..start();
      final prepared = prepare ? await VolunteerRelay.prepare() : null;
      if (prepare) {
        stdout.writeln('Preparation took ${elapsed.elapsedMilliseconds} ms');
      }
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
      final address = lan == null
          ? InternetAddress.loopbackIPv6
          : InternetAddress(lan);
      if (lan != null) {
        expect(env['XV_ANDROID_BRIDGE'], isNotNull);
        expect(
          await volunteerAddresses().then((ips) => ips.map((ip) => ip.address)),
          contains(lan),
        );
      }
      final socket = await ServerSocket.bind(address, volunteerPort);
      final port = socket.port;
      await socket.close();
      final workspace = await Directory.systemTemp.createTemp('xv-v-');
      addTearDown(() => workspace.delete(recursive: true));
      var permitted = true;
      elapsed.reset();
      final relay =
          prepared != null || lan != null || env['XVEIL_VOLUNTEER_FRESH'] == '1'
          ? await VolunteerRelay.start(
              prepared: prepared,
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
      if (prepared != null) {
        stdout.writeln(
          'Prepared relay ready in ${elapsed.elapsedMilliseconds} ms',
        );
        await expectLater(
          VolunteerRelay.start(
            prepared: prepared,
            parent: workspace,
            address: address,
            port: port,
            seconds: 90,
            permitted: () => true,
            lib: lib,
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('consumed'),
            ),
          ),
        );
      }
      // The NAT stand assigns a separate outbound link to each client.
      // Yggdrasil mode bridges A only. Neither client gets a direct invite.
      final invite = relay.invite;
      expect(await relay.reachableOffer(owner: alice), isNull);
      final remote = viaBridge(invite);
      final second = viaBridge(invite, second: true);
      for (final (node, target) in [(a, remote), (b, second)]) {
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
      expect((await relay.reachableOffer(owner: alice))?.uri, invite.toUri());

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
    timeout: const Timeout(Duration(minutes: 30)),
  );
  test(
    'separate relay identity survives a new lease on another port',
    () async {
      final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(path!));
      final stand = IsolatedChatStand(lib, ['201::1', '201::2']);
      final a = await stand.start(0);
      final b = await stand.start(1);
      final alice = a.invite.nodeId, bob = b.invite.nodeId;
      var left = await stand.chat(a.client, a.path, b.invite);
      final right = await stand.chat(b.client, b.path, a.invite);
      final parent = await Directory.systemTemp.createTemp('xv-renew-');
      addTearDown(() => parent.delete(recursive: true));
      final fresh = env['XVEIL_VOLUNTEER_FRESH'] == '1';
      var key = 0;
      VolunteerIdentities keys() => fresh
          ? VolunteerIdentities(left.store, alice)
          : VolunteerIdentities.testing(
              left.store,
              alice,
              () => File(
                'test/native/fixtures/public_discovery_identity_${key++}.toml',
              ).readAsString(),
            );
      expect(await keys().mode(), isNull);
      final ports = <ServerSocket>[];
      for (var i = 0; i < 3; i++) {
        final socket = await ServerSocket.bind(InternetAddress.loopbackIPv6, 0);
        addTearDown(socket.close);
        ports.add(socket);
      }
      final expected = <String, String>{};
      BootstrapInvite? previous;
      for (final socket in ports) {
        final rotate = expected.length == 2;
        if (previous == null || rotate) await keys().replace(() => true);
        await left.close();
        left = await stand.chat(a.client, a.path, b.invite, reopen: true);
        expect(await keys().mode(), isTrue);
        expect(await VolunteerIdentities(left.store, bob).mode(), isNull);
        expect(await VolunteerIdentities(right.store, alice).mode(), isNull);
        await keys().select(false, () => true);
        await expectLater(keys().forStart(), throwsStateError);
        await keys().select(true, () => true);
        final text = 'Queued before lease ${expected.length + 1}';
        await left.service.sendText(bob, text);
        final queued = (await left.store.loadMessages(
          bob.hex,
        )).singleWhere((m) => m.body == text);
        expect(queued.status, isNot(MessageStatus.delivered));
        expect(await right.store.loadMessageById(alice.hex, queued.id), isNull);
        expected[queued.id] = text;
        final port = socket.port;
        await socket.close();
        final clock = Stopwatch()..start();
        final relay = await VolunteerRelay.start(
          address: InternetAddress.loopbackIPv6,
          parent: parent,
          port: port,
          seconds: 90,
          lib: lib,
          permitted: () => true,
          prepared: await keys().forStart(),
        );
        addTearDown(relay.stop);
        stdout.writeln(
          'Lease ${expected.length} ready in ${clock.elapsedMilliseconds} ms',
        );
        final invite = relay.invite;
        expect(invite.nodeId, isNot(anyOf(alice, bob)));
        if (previous != null) {
          expect(
            invite.nodeId,
            rotate ? isNot(previous.nodeId) : previous.nodeId,
          );
          expect(invite.transport, isNot(previous.transport));
        }
        previous = invite;
        for (final client in [b.client, a.client]) {
          await client.joinInvite(invite.toUri());
        }
        await until('relay did not resume on port $port', () async {
          for (final client in [a.client, b.client]) {
            final live = (await client.peers()).where((p) => p.isActive);
            if (live.length != 1 ||
                live.single.nodeId != invite.nodeId ||
                live.single.relayCapable != true) {
              return false;
            }
          }
          return true;
        });
        await until(
          'missing receipt on port $port',
          () async =>
              (await left.store.loadMessageById(bob.hex, queued.id))?.status ==
              MessageStatus.delivered,
        );
        await relay.stop();
        expect(await parent.list().isEmpty, isTrue);
        await until(
          'old relay still active',
          () async =>
              !(await a.client.peers()).any((p) => p.isActive) &&
              !(await b.client.peers()).any((p) => p.isActive),
        );
      }
      for (final (store, peer) in [(left.store, bob), (right.store, alice)]) {
        final messages = await store.loadMessages(peer.hex);
        expect(messages, hasLength(3));
        expect({for (final m in messages) m.id: m.body}, expected);
      }
    },
    skip: path == null || hv == null || bridge != null || lan != null,
    timeout: Timeout(
      Duration(minutes: env['XVEIL_VOLUNTEER_FRESH'] == '1' ? 45 : 3),
    ),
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
      final late = env['XV_VOLUNTEER_SPLIT'] == 'late';
      final split = late || env['XV_VOLUNTEER_SPLIT'] == '1';
      final bobPath = split ? await StandGate.open(original.port) : null;
      final secondPin = bobPath == null
          ? pin
          : BootstrapPeerCfg(
              transport: 'tcp://[::1]:${bobPath.port}',
              publicKey: pin.publicKey,
              nonce: pin.nonce,
            );
      StandGate? alicePath;
      final stacks = [
        for (final (node, seed) in [(a, pin), (b, secondPin)])
          RealVeilStack.overParts(
            controller: StaticNodeController(
              const NodeStatus(phase: NodePhase.connected),
            ),
            transport: node.client,
            myInvite: node.invite,
            registeredSeeds: [seed],
            joinEndpoint: node.client.joinP2PEndpoint,
          ),
      ];
      Future<void> restore({
        bool initial = false,
        bool aliceOnly = false,
      }) async {
        for (final (stack, seed) in [
          (stacks.first, pin),
          if (!aliceOnly) (stacks.last, secondPin),
        ]) {
          // In the asymmetric case, register once at boot. Neither client
          // receives an explicit redial when its route recovers.
          if (initial || !split) expect(await stack.redialSeeds(), 1);
          await until(
            'pinned relay unavailable',
            () async => await stack.onlineRegularRelay() == seed,
            timeout: Duration(seconds: late ? 105 : 35),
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
      final texts = <String, (String, bool)>{};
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
        expect(texts.containsKey(msg.id), isFalse);
        texts[msg.id] = (body, reply);
        if (connect != null) {
          expect(msg.status, isNot(MessageStatus.delivered));
          expect(
            await receiver.store.loadMessageById(from.hex, msg.id),
            isNull,
          );
          await connect();
          if (!split) await sender.service.reconcileOnConnect();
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

      await restore(initial: true);
      await only(original.invite);
      await exchange('before outage');
      final groups = env['XV_VOLUNTEER_GROUPS'] == '1';
      final conversations = <NodeId, NodeId?>{};
      final expected = <NodeId, Set<(String, String)>>{};
      late GroupService owner, member;
      Future<bool> matches(GroupService service) async {
        for (final entry in conversations.entries) {
          final rows = await service.messagesOf(
            entry.key,
            channelId: entry.value,
          );
          final records = expected[entry.key]!;
          if (rows.length < records.length) return false;
          expect(rows.map((m) => (m.ref, m.body)), unorderedEquals(records));
        }
        return true;
      }

      Future<bool> groupsDrained() async {
        for (final store in [left.store, right.store]) {
          final rows = await store.pendingOutboxFrames();
          if (rows.any(
            (row) =>
                row.frameId.startsWith('grp:') ||
                row.frameId.startsWith('grpc:'),
          )) {
            return false;
          }
        }
        return true;
      }

      Future<void> checkGroups(String stage) async {
        if (!groups) return;
        await until(
          'group delivery $stage',
          () async =>
              await matches(owner) &&
              await matches(member) &&
              await groupsDrained(),
        );
        stdout.writeln('Group and channel verified $stage');
      }

      Future<void> postGroups(String stage, {bool offline = false}) async {
        if (!groups) return;
        for (final entry in conversations.entries) {
          final sender = entry.value == null ? owner : member;
          final body = '${entry.value == null ? "group" : "channel"} $stage';
          expect(
            await sender.postMessage(entry.key, body, channelId: entry.value),
            isTrue,
          );
          final row = (await sender.messagesOf(
            entry.key,
            channelId: entry.value,
          )).singleWhere((m) => m.body == body);
          expect(expected[entry.key]!.add((row.ref, body)), isTrue);
          if (offline) {
            final store = entry.value == null ? left.store : right.store;
            await until(
              '$body queued',
              () async => (await store.pendingOutboxFrames()).any(
                (r) => r.frameId.startsWith('grp:${entry.key.hex}:'),
              ),
            );
          }
        }
        if (offline) {
          expect(await matches(owner), isFalse);
          expect(await matches(member), isFalse);
        } else {
          await checkGroups(stage);
        }
      }

      if (groups) {
        owner = await stand.groups(
          0,
          alice,
          a.client,
          left.store,
          left.service,
        );
        member = await stand.groups(
          1,
          bob,
          b.client,
          right.store,
          right.service,
        );
        final gid = await owner.createGroup('Relay handover');
        expect(
          await owner.addControlOp(
            gid,
            ControlOp.addMember,
            target: bob,
            role: GroupRole.member,
          ),
          isTrue,
        );
        await until(
          'group membership',
          () async => (await member.stateOf(gid))?.isMember(bob) == true,
        );
        final room = await stand.exerciseChannel(owner, member, bob, until);
        conversations[gid] = null;
        conversations[room.space] = room.channel;
        for (final entry in conversations.entries) {
          expected[entry.key] = (await owner.messagesOf(
            entry.key,
            channelId: entry.value,
          )).map((m) => (m.ref, m.body)).toSet();
        }
        await checkGroups('before outage');
      }
      bobPath?.cut();
      await original.stop();
      await only(null);
      await postGroups('during outage', offline: true);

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
          // In the split case keep the isolated client on the Yggdrasil
          // path for the full exchange between the two relays.
          var firstRoute = viaBridge(invite);
          if (split) {
            alicePath = await StandGate.open(Uri.parse(invite.transport!).port);
            firstRoute = BootstrapInvite(
              publicKey: invite.publicKey,
              nonce: invite.nonce,
              algo: invite.algo,
              transport: 'tcp://[::1]:${alicePath!.port}',
            );
          }
          await stacks.first.joinVolunteer(firstRoute);
          await stacks.last.joinVolunteer(split ? viaBridge(invite) : invite);
          await only(invite);
          expect(await stacks.first.onlineRegularRelay(), isNull);
        },
      );

      await checkGroups('through volunteer alone');
      if (groups) await only(host.invite!);
      final volunteerId = host.invite!.nodeId;
      final recoveryClock = Stopwatch()..start();
      final restored = await stand.start(
        2,
        regularRelay: true,
        listenPort: original.port,
      );
      expect(restored.invite.nodeId, original.invite.nodeId);
      await restore(aliceOnly: split);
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
      if (bobPath != null) {
        alicePath!.cut();
        Future<bool> divided() async {
          for (final (stack, id) in [
            (stacks.first, restored.invite.nodeId),
            (stacks.last, volunteerId),
          ]) {
            final live = (await stack.transport.peers()).where(
              (p) => p.isActive,
            );
            if (live.length != 1 ||
                live.single.nodeId != id ||
                live.single.relayCapable != true) {
              return false;
            }
          }
          return true;
        }

        await until('clients still have a common relay', divided);
        await postGroups('across the handover link');
        if (groups) expect(await divided(), isTrue);
        await exchange('across the handover link');
        await exchange('back across the handover link', reply: true);
        expect(await divided(), isTrue);
        expect(host.phase, VolunteerPhase.returning);
        if (!late) {
          bobPath.resume();
          await restore();
        }
      }
      await exchange('during overlap');
      expect(host.phase, VolunteerPhase.returning);
      // A 30 s continuous return is sampled every 5 s. A tick just
      // before the boundary leaves another full interval. Check the
      // decision separately from the native stop and directory cleanup.
      await until(
        'handover never initiated shutdown',
        () async => !host.active,
        timeout: const Duration(seconds: 40),
      );
      expect(
        recoveryClock.elapsed,
        greaterThanOrEqualTo(const Duration(seconds: 30)),
      );
      await until(
        'native shutdown did not finish',
        () async => host.phase != VolunteerPhase.stopping,
        timeout: const Duration(seconds: 20),
      );
      expect(host.phase, VolunteerPhase.restored);
      expect(await parent.list().isEmpty, isTrue);
      if (late) {
        await until(
          'isolated client retained a route',
          () async => !(await b.client.peers()).any((p) => p.isActive),
        );
        expect(await stacks.first.onlineRegularRelay(), pin);
        await postGroups('after volunteer shutdown', offline: true);
        await exchange(
          'queued after volunteer shutdown',
          reply: true,
          connect: () async {
            bobPath!.resume();
            await restore();
          },
        );
      }
      await only(restored.invite);
      await checkGroups('after regular relay recovery');
      await exchange('after recovery', reply: true);
      await left.service.reconcileOnConnect();
      await right.service.reconcileOnConnect();
      await exchange('after reconcile');
      if (groups) {
        await postGroups('after reconcile');
        await stand.closeGroups(left.service, owner);
        await stand.closeGroups(right.service, member);
      }
      await left.close();
      await right.close();
      expect(
        texts,
        hasLength(
          late
              ? 8
              : split
              ? 7
              : 5,
        ),
      );
      for (final (node, peer) in [(a, b.invite), (b, a.invite)]) {
        final reopened = await stand.chat(
          node.client,
          node.path,
          peer,
          reopen: true,
        );
        final history = await reopened.store.loadMessages(peer.nodeId.hex);
        if (groups) {
          final service = await stand.groups(
            node == a ? 0 : 1,
            node.invite.nodeId,
            node.client,
            reopened.store,
            reopened.service,
          );
          expect(await matches(service), isTrue);
          expect(
            (await reopened.store.pendingOutboxFrames()).where(
              (row) =>
                  row.frameId.startsWith('grp:') ||
                  row.frameId.startsWith('grpc:'),
            ),
            isEmpty,
          );
          await stand.closeGroups(reopened.service, service);
        }
        expect(history.map((m) => m.id), unorderedEquals(texts.keys));
        for (final row in history) {
          final (body, reply) = texts[row.id]!;
          expect(row.body, body);
          final outgoing = reply == (node == b);
          expect(
            row.direction,
            outgoing ? MessageDirection.outgoing : MessageDirection.incoming,
          );
          if (outgoing) expect(row.status, MessageStatus.delivered);
        }
        await reopened.close();
      }
    },
    skip: path == null || hv == null,
    timeout: const Timeout(Duration(minutes: 5)),
  );
  test(
    'two isolated volunteers merge and drain both encrypted outboxes',
    () async {
      final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(path!));
      final stand = IsolatedChatStand(lib, ['201::1', '201::2']);
      final a = await stand.start(0);
      final b = await stand.start(1);
      final alice = a.invite.nodeId, bob = b.invite.nodeId;
      final parent = await Directory.systemTemp.createTemp('xv-split-');
      addTearDown(() => parent.delete(recursive: true));
      Future<VolunteerRelay> boot(int index, int port) async {
        final socket = await ServerSocket.bind(
          InternetAddress.loopbackIPv6,
          port,
        );
        final assigned = socket.port;
        await socket.close();
        final relay = await VolunteerRelay.startFixture(
          parent: parent,
          port: assigned,
          seconds: 240,
          lib: lib,
          permitted: () => true,
          identity: await File(
            'test/native/fixtures/public_discovery_identity_$index.toml',
          ).readAsString(),
        );
        addTearDown(relay.stop);
        return relay;
      }

      final west = await boot(0, 0);
      final east = await boot(1, volunteerPort);
      await a.client.joinInvite(west.invite.toUri());
      // With double NAT, A and west share a LAN. West and B dial east
      // through separate subscriber links. East cannot initiate either link.
      await b.client.joinInvite(viaBridge(east.invite, second: true).toUri());
      Future<bool> separated() async {
        for (final (client, relay) in [(a.client, west), (b.client, east)]) {
          final peers = (await client.peers()).where((p) => p.isActive);
          if (peers.length != 1 ||
              peers.single.nodeId != relay.invite.nodeId ||
              peers.single.relayCapable != true) {
            return false;
          }
        }
        return true;
      }

      await until('isolated segments unavailable', separated);
      var left = await stand.chat(a.client, a.path, b.invite);
      var right = await stand.chat(b.client, b.path, a.invite);
      await Future.wait([
        left.service.sendText(bob, 'from west'),
        right.service.sendText(alice, 'from east'),
      ]);
      await left.close();
      await right.close();
      left = await stand.chat(a.client, a.path, b.invite, reopen: true);
      right = await stand.chat(b.client, b.path, a.invite, reopen: true);
      final one = (await left.store.loadMessages(bob.hex)).single;
      final two = (await right.store.loadMessages(alice.hex)).single;
      expect(one.body, 'from west');
      expect(two.body, 'from east');
      expect(one.id, isNot(two.id));
      for (final msg in [one, two]) {
        expect(msg.status, isNot(MessageStatus.delivered));
      }
      expect(await separated(), isTrue);

      // Only the two volunteers learn how to bridge the partition.
      final other = viaBridge(east.invite);
      final gateway = await StandGate.open(Uri.parse(other.transport!).port);
      await west.handover(
        BootstrapPeerCfg(
          transport: 'tcp://[::1]:${gateway.port}',
          publicKey: base64.encode(other.publicKey),
          nonce: base64.encode(other.nonce),
        ),
      );
      Future<void> check(String id, String body, bool eastbound) async {
        final sender = eastbound ? left : right;
        final receiver = eastbound ? right : left;
        final to = eastbound ? bob : alice, from = eastbound ? alice : bob;
        await until(
          'missing $body',
          () async =>
              (await receiver.store.loadMessageById(from.hex, id))?.body ==
              body,
        );
        await until(
          'no receipt for $body',
          () async =>
              (await sender.store.loadMessageById(to.hex, id))?.status ==
              MessageStatus.delivered,
        );
      }

      await check(one.id, one.body, true);
      await check(two.id, two.body, false);
      expect(await separated(), isTrue);
      await left.service.reconcileOnConnect();
      await right.service.reconcileOnConnect();
      expect(gateway.links, isNotEmpty);
      gateway.cut();
      await until('link did not close', () async => gateway.links.isEmpty);
      await left.service.sendText(bob, 'during second partition');
      final pending = (await left.store.loadMessages(
        bob.hex,
      )).singleWhere((m) => m.body == 'during second partition');
      await Future<void>.delayed(const Duration(seconds: 5));
      expect(await right.store.loadMessageById(alice.hex, pending.id), isNull);
      expect(
        (await left.store.loadMessageById(bob.hex, pending.id))!.status,
        isNot(MessageStatus.delivered),
      );
      expect(await separated(), isTrue);
      gateway.resume();
      await until(
        'no automatic relay redial',
        () async => gateway.links.length == 2,
      );
      await check(pending.id, pending.body, true);
      await left.service.sendText(bob, 'after merge');
      final three = (await left.store.loadMessages(
        bob.hex,
      )).singleWhere((m) => m.body == 'after merge');
      await check(three.id, three.body, true);
      expect(await separated(), isTrue);
      await left.close();
      await right.close();
      for (final (node, peer) in [(a, b.invite), (b, a.invite)]) {
        final history = await stand.chat(
          node.client,
          node.path,
          peer,
          reopen: true,
        );
        expect(
          (await history.store.loadMessages(peer.nodeId.hex)).map((m) => m.id),
          unorderedEquals([one.id, two.id, pending.id, three.id]),
        );
        await history.close();
      }
    },
    skip: path == null || hv == null,
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
