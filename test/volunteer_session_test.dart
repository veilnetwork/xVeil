import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_flutter/veil_ffi.dart' show VeilException;
import 'package:xveil/data/node/volunteer_relay.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/features/settings/volunteer_relay_tile.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/volunteer_session.dart';

BootstrapInvite link([String address = 'tcp://192.168.3.8:1234']) =>
    BootstrapInvite(
      publicKey: Uint8List(32),
      nonce: Uint8List(4),
      transport: address,
    );

class _Transport implements VeilTransport {
  List<PeerInfo> current = [];
  @override
  Future<List<PeerInfo>> peers() async => current;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lease implements RelayLease {
  @override
  final invite = link();
  @override
  bool stopping = false;
  final links = <BootstrapPeerCfg>[];
  Completer<void>? registration;
  @override
  Future<void> handover(BootstrapPeerCfg pin) async {
    links.add(pin);
    await registration?.future;
  }

  @override
  Future<void> stop() async {
    stopping = true;
  }
}

void main() {
  testWidgets('volunteer waits for its own IPC listener after config', (
    tester,
  ) async {
    var calls = 0;
    final result = connectVolunteerIpc(
      connect: () async {
        if (++calls < 3) throw VeilException('listener not bound');
        return 42;
      },
      permitted: () => true,
      remaining: () => const Duration(seconds: 60),
    );
    await tester.pump();
    expect(calls, 1);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(await result, 42);
    expect(calls, 3);
  });

  for (final expired in [true, false]) {
    testWidgets('IPC retries stop on ${expired ? "expiry" : "withdrawal"}', (
      tester,
    ) async {
      var calls = 0;
      final result = connectVolunteerIpc(
        connect: () async {
          calls++;
          throw VeilException('not ready');
        },
        permitted: () => expired || calls == 0,
        remaining: () =>
            expired && calls > 0 ? Duration.zero : const Duration(seconds: 60),
      );
      final check = expectLater(
        result,
        throwsA(expired ? isA<TimeoutException>() : isStateError),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await check;
      expect(calls, 1);
    });
  }

  final ip = InternetAddress('192.168.3.8');
  const pin = BootstrapPeerCfg(
    transport: 'tcp://10.0.0.1:42',
    publicKey: 'test',
    nonce: 'test',
  );
  late bool plugged, online;
  late _Lease lease;
  late VolunteerSession session;
  late int joins, boots, preparations, warmBoots;
  late Future<bool> Function(BootstrapInvite) check;
  Completer<void>? gate;
  late bool Function() permitted;
  Duration elapsed = Duration.zero;
  setUp(() {
    lease = _Lease();
    gate = null;
    joins = boots = preparations = warmBoots = 0;
    check = (_) async => true;
    plugged = true;
    online = false;
    elapsed = Duration.zero;
    session = VolunteerSession(
      power: () async => plugged,
      prepareBoot: () async {
        preparations++;
        await gate?.future;
        return (address, check) async {
          warmBoots++;
          permitted = check;
          return lease;
        };
      },
      regular: () async => online ? pin : null,
      boot: (address, check) async {
        boots++;
        permitted = check;
        await gate?.future;
        return lease;
      },
      join: (peer) async {
        joins++;
      },
      delay: Duration.zero,
      elapsed: () => elapsed,
      confirmed: (target) => check(target),
    );
  });

  Future<void> tick(WidgetTester tester, [int seconds = 5]) async {
    elapsed += Duration(seconds: seconds);
    await tester.pump(Duration(seconds: seconds));
  }

  Future<void> start(WidgetTester tester) async {
    unawaited(session.start(ip));
    await tester.pump();
    await tick(tester, 0);
  }

  test(
    'handover uses only a configured active relay and prefers its live address',
    () async {
      final transport = _Transport();
      final known = link();
      BootstrapPeerCfg seed(String address) => BootstrapPeerCfg(
        transport: address,
        publicKey: base64.encode(known.publicKey),
        nonce: base64.encode(known.nonce),
      );
      final first = seed('tcp://10.1.1.1:42'),
          second = seed('tcp://10.1.1.2:42');
      final stack = RealVeilStack.overParts(
        controller: StaticNodeController(NodeStatus.stopped),
        myInvite: BootstrapInvite(
          publicKey: Uint8List(32)..first = 1,
          nonce: Uint8List(4),
        ),
        transport: transport,
        registeredSeeds: [first, second],
      );
      PeerInfo peer(
        String uri, {
        bool relay = true,
        PeerState state = PeerState.active,
        BootstrapInvite? other,
      }) => PeerInfo(
        nodeId: (other ?? known).nodeId,
        state: state,
        direction: PeerDirection.outbound,
        transport: uri,
        relayCapable: relay,
      );
      transport.current = [
        peer(first.transport, other: stack.myInvite),
        peer(first.transport, relay: false),
        peer(second.transport, state: PeerState.closed),
      ];
      expect(await stack.onlineRegularRelay(), isNull);
      transport.current = [peer(second.transport)];
      expect(await stack.onlineRegularRelay(), same(second));
      transport.current = [peer('tcp://10.0.0.99:4567')];
      expect(await stack.onlineRegularRelay(), same(first));
    },
  );

  testWidgets(
    'prepare online, start once only after outage and recheck power',
    (tester) async {
      online = true;
      await session.prepare();
      expect(session.prepared, isTrue);
      expect(session.invite, isNull);
      expect(session.active, isFalse);
      await session.prepare();
      expect(preparations, 1);
      await start(tester);
      expect(session.phase, VolunteerPhase.restored);
      online = plugged = false;
      await start(tester);
      expect(session.phase, VolunteerPhase.power);
      expect(session.prepared, isTrue);
      expect(warmBoots, 0);
      plugged = true;
      await start(tester);
      expect(warmBoots, 1);
      expect(boots, 0);
      expect(session.invite, lease.invite);
      expect(session.prepared, isFalse);
      await session.stop();
      lease = _Lease();
      await start(tester);
      expect(boots, 1);
      expect(warmBoots, 1);
      await session.stop();
    },
  );

  testWidgets('discard during startup never triggers cold provisioning', (
    tester,
  ) async {
    await session.prepare();
    final pending = session.start(ip);
    session.discardPreparation();
    await tester.pump();
    await tick(tester, 0);
    await pending;
    expect(session.phase, VolunteerPhase.failed);
    expect(boots, 0);
    expect(warmBoots, 0);
    expect(session.invite, isNull);
    session.dispose();
  });

  testWidgets('expiry, discard and profile disposal release the preparation', (
    tester,
  ) async {
    await session.prepare();
    await tick(tester, PreparedVolunteer.lifetime.inSeconds - 1);
    expect(session.prepared, isTrue);
    await tick(tester, 1);
    expect(session.prepared, isFalse);
    await session.prepare();
    session.discardPreparation();
    expect(session.prepared, isFalse);
    await session.prepare();
    session.dispose();
    expect(session.prepared, isFalse);
    expect(session.canPrepare, isFalse);
    expect(boots + warmBoots, 0);
  });

  testWidgets('lost power or cancellation drops a late preparation', (
    tester,
  ) async {
    plugged = false;
    await session.prepare();
    expect(preparations, 0);
    for (final cancel in [true, false]) {
      plugged = true;
      gate = Completer<void>();
      final preparing = session.prepare();
      await tester.pump();
      expect(session.phase, VolunteerPhase.staging);
      await start(tester);
      if (cancel) {
        await session.stop();
      } else {
        plugged = false;
        await tick(tester);
        expect(session.phase, VolunteerPhase.power);
      }
      gate!.complete();
      await preparing;
      expect(session.prepared, isFalse);
      expect(boots + warmBoots, 0);
    }
  });

  testWidgets('preparing in the settings tile opens no listener', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [volunteerSessionProvider.overrideWithValue(session)],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(child: VolunteerRelayTile()),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Temporary relay'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Prepare in advance'));
    await tester.pumpAndSettle();
    expect(session.prepared, isTrue);
    expect(session.invite, isNull);
    expect(find.text('Run for up to 15 minutes'), findsOneWidget);
    await tester.tap(find.text('Discard identity'));
    await tester.pumpAndSettle();
    expect(session.prepared, isFalse);
    expect(boots + warmBoots, 0);
  });

  testWidgets('requires power and absence of pinned relay', (tester) async {
    plugged = false;
    await start(tester);
    expect(session.phase, VolunteerPhase.power);
    plugged = online = true;
    await start(tester);
    expect(session.phase, VolunteerPhase.restored);
    expect(boots, 0);
  });
  testWidgets('loss of power stops the lease', (tester) async {
    await start(tester);
    expect(session.invite, lease.invite);
    plugged = false;
    await tick(tester);
    expect(lease.stopping, isTrue);
    expect(session.phase, VolunteerPhase.power);
    expect(permitted(), isFalse);
  });
  testWidgets('cancel during preparation disposes late result', (tester) async {
    gate = Completer<void>();
    await start(tester);
    expect(permitted(), isTrue);
    await session.stop();
    gate!.complete();
    await tester.pump();
    expect(lease.stopping, isTrue);
    expect(session.invite, isNull);
    expect(session.phase, VolunteerPhase.idle);
  });
  testWidgets('profile retirement revokes all actions', (tester) async {
    await start(tester);
    session.dispose();
    expect(permitted(), isFalse);
    expect(lease.stopping, isTrue);
    await expectLater(session.join(link()), throwsStateError);
    await start(tester);
    expect(boots, 1);
    expect(joins, 0);
  });
  testWidgets('separate permission links only once per lease', (tester) async {
    unawaited(session.start(ip, handover: true));
    await tester.pump();
    await tick(tester, 0);
    expect(lease.links, isEmpty);
    online = true;
    await tick(tester);
    await tick(tester);
    expect(lease.links, [pin]);
    await session.stop();
  });
  testWidgets('waits for continuous recovery', (tester) async {
    await start(tester);
    online = true;
    await tick(tester);
    expect(session.phase, VolunteerPhase.returning);
    expect(lease.links, isEmpty);
    expect(session.invite, isNull);
    online = false;
    await tick(tester);
    expect(session.invite, isNotNull);
    online = true;
    await tick(tester);
    for (var i = 0; i < 5; i++) {
      await tick(tester);
    }
    expect(lease.stopping, isFalse);
    await tick(tester);
    expect(session.phase, VolunteerPhase.restored);
    expect(lease.stopping, isTrue);
  });
  testWidgets('suspension invalidates the power sample', (tester) async {
    await start(tester);
    await tick(tester, 20);
    expect(session.phase, VolunteerPhase.power);
    expect(lease.stopping, isTrue);
  });

  testWidgets('a suspended lease hides its invite before the monitor runs', (
    tester,
  ) async {
    await start(tester);
    elapsed += const Duration(seconds: 15);
    expect(session.invite, isNull);
    expect(permitted(), isFalse);
    lease.stopping = true;
    await tester.pump(const Duration(seconds: 5));
    expect(session.phase, VolunteerPhase.power);
  });

  testWidgets('sleep during start invalidates the prepared identity', (
    tester,
  ) async {
    await session.prepare();
    final pending = session.start(ip);
    await tester.pump();
    elapsed += PreparedVolunteer.lifetime;
    expect(session.prepared, isFalse);
    await tick(tester, 0);
    await pending;
    expect(boots + warmBoots, 0);
    expect(session.phase, VolunteerPhase.power);
    session.dispose();
  });

  testWidgets('detects native lease expiry', (tester) async {
    await start(tester);
    lease.stopping = true;
    expect(session.invite, isNull);
    await tick(tester);
    expect(session.phase, VolunteerPhase.expired);
  });
  test('only canonical links to specific IPs', () {
    expect(parseVolunteer(link('tcp://[201::1]:2345').toUri()), isNotNull);
    for (final address in [
      'tcp://0.0.0.0:44',
      'tcp://127.0.0.1:42',
      'tcp://[::1]:80',
      'tcp://[::ffff:7f00:1]:42',
      'tcp://169.254.1.1:43',
      'tcp://example.org:43',
      'tcp://10.1.2.3:65536',
      'tcp://10.1.2.3:42/path',
      'udp://10.1.2.3:43',
    ]) {
      expect(parseVolunteer(link(address).toUri()), isNull, reason: address);
    }
    expect(parseVolunteer('${link().toUri()}&a=ed25519'), isNull);
  });
  BootstrapInvite otherRelay() => BootstrapInvite(
    publicKey: Uint8List(32)..[0] = 3,
    nonce: Uint8List(4)..[0] = 7,
    transport: 'tcp://[201::1]:2345',
  );

  testWidgets('only a current lease can link a distinct trusted relay', (
    tester,
  ) async {
    final other = otherRelay();
    await expectLater(session.bridge(other), throwsStateError);
    await start(tester);
    await expectLater(session.bridge(link()), throwsStateError);
    await expectLater(session.bridge(link(other.transport!)), throwsStateError);
    await expectLater(
      session.bridge(
        BootstrapInvite(
          publicKey: other.publicKey,
          nonce: other.nonce,
          transport: 'tcp://[::1]:88',
        ),
      ),
      throwsStateError,
    );
    expect(lease.links, isEmpty);
    final first = session.bridge(other);
    await expectLater(session.bridge(other), throwsStateError);
    await first;
    expect(lease.links.single.transport, other.transport);
    expect(lease.links.single.publicKey, base64.encode(other.publicKey));
    expect(lease.links.single.nonce, base64.encode(other.nonce));
    expect(joins, 0);
    await session.stop();
    lease = _Lease();
    await start(tester);
    expect(session.canBridge(other), isTrue);
    elapsed += const Duration(seconds: 16);
    await expectLater(session.bridge(other), throwsStateError);
    expect(lease.links, isEmpty);
    await session.stop();
  });

  testWidgets('failed registration permits retry only within the same lease', (
    tester,
  ) async {
    await start(tester);
    final other = otherRelay();
    lease.registration = Completer<void>();
    final failed = expectLater(session.bridge(other), throwsStateError);
    lease.registration!.completeError(StateError('registration failed'));
    await failed;
    expect(session.canBridge(other), isTrue);
    final late = Completer<void>();
    lease.registration = late;
    final previous = expectLater(session.bridge(other), throwsStateError);
    await session.stop();
    lease = _Lease();
    await start(tester);
    await session.bridge(other);
    late.complete();
    await previous;
    expect(session.canBridge(other), isFalse);
    expect(lease.links, hasLength(1));
    await session.stop();
  });

  testWidgets('linking volunteers requires a separate action', (tester) async {
    await start(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [volunteerSessionProvider.overrideWithValue(session)],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(child: VolunteerRelayTile()),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Temporary relay'));
    await tester.pumpAndSettle();
    final button = find.text('Link two temporary relays');
    expect(button, findsNothing);
    await tester.enterText(find.byType(TextField), otherRelay().toUri());
    await tester.pumpAndSettle();
    expect(lease.links, isEmpty);
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(lease.links.single.transport, otherRelay().transport);
    expect(joins, 0);
    expect(button, findsNothing);
    await session.stop();
  });

  testWidgets('registration alone cannot confirm a stopped relay', (
    tester,
  ) async {
    check = (_) async => false;
    final pending = session.join(link());
    await tester.pump();
    await tick(tester, 8);
    expect(await pending, isFalse);
    expect(joins, 1);
  });

  testWidgets('a late successful peer query cannot outlive the profile', (
    tester,
  ) async {
    final result = Completer<bool>();
    check = (_) => result.future;
    final pending = session.join(link());
    await tester.pump();
    session.dispose();
    result.complete(true);
    await tester.pump();
    expect(await pending, isFalse);
  });

  group('reusable volunteer identity', () {
    late HiddenVolumeStorage storage;
    late VolunteerIdentities identities;
    final device = link().nodeId;
    var savedStarts = 0;
    var builds = 0;
    VolunteerSession controller() => VolunteerSession(
      power: () async => plugged,
      regular: () async => null,
      join: (_) async {},
      delay: Duration.zero,
      elapsed: () => elapsed,
      identities: identities,
      boot: (address, current) async {
        boots++;
        return lease;
      },
      savedBoot: (address, current) async {
        await identities.forStart();
        savedStarts++;
        return lease;
      },
    );

    setUp(() async {
      builds = savedStarts = 0;
      storage = HiddenVolumeStorage(
        ({required password, required create}) => FakeKvLogStore(),
      );
      await storage.open(password: 'test', createIfMissing: true);
      await storage.saveNodeConfig('chat config');
      identities = VolunteerIdentities.testing(storage, device, () async {
        builds++;
        await gate?.future;
        return 'test relay $builds';
      });
    });
    tearDown(() async {
      session.dispose();
      await storage.close();
    });

    testWidgets('opt-in survives restart and can switch back without mining', (
      tester,
    ) async {
      session = controller();
      await tester.pump();
      expect(session.hasSaved, isFalse);
      expect(session.reusable, isFalse);
      await session.createReusable();
      expect(session.reusable, isTrue);
      expect(boots + savedStarts, 0);
      session.dispose();
      session = controller();
      await tester.pump();
      expect(session.reusable, isTrue);
      await start(tester);
      expect(savedStarts, 1);
      await session.createReusable();
      await session.selectReusable(false);
      expect(session.reusable, isTrue);
      await session.stop();
      lease = _Lease();
      await session.selectReusable(false);
      expect(await identities.mode(), isFalse);
      await start(tester);
      expect(boots, 1);
      await session.stop();
      await session.selectReusable(true);
      expect(builds, 1);
      expect(await storage.loadVolunteerConfig(device), 'test relay 1');
      expect(await storage.loadNodeConfig(), 'chat config');
    });

    testWidgets('cancel, failure and power loss keep the previous key', (
      tester,
    ) async {
      session = controller();
      await tester.pump();
      await session.createReusable();
      for (final reason in ['cancel', 'failure', 'power', 'dispose']) {
        gate = Completer<void>();
        final replacement = session.createReusable();
        await tester.pump();
        expect(session.phase, VolunteerPhase.staging);
        if (reason == 'cancel') await session.stop();
        if (reason == 'power') {
          plugged = false;
          await tick(tester);
          plugged = true;
        }
        if (reason == 'dispose') session.dispose();
        if (reason == 'failure') {
          gate!.completeError(StateError('provision failed'));
        } else {
          gate!.complete();
        }
        await replacement;
        expect(await storage.loadVolunteerConfig(device), 'test relay 1');
      }
      session = controller();
      await tester.pump();
    });

    testWidgets('a refused storage commit preserves the saved ID and mode', (
      tester,
    ) async {
      await identities.replace(() => true);
      identities = VolunteerIdentities.testing(
        storage,
        device,
        () async => 'x' * (kFakeMaxValueBytes + 1),
      );
      session = controller();
      await tester.pump();
      await session.createReusable();
      expect(session.phase, VolunteerPhase.failed);
      expect(session.canStart, isTrue);
      expect(session.reusable, isTrue);
      expect(await identities.mode(), isTrue);
      expect(await storage.loadVolunteerConfig(device), 'test relay 1');
      expect(await storage.loadNodeConfig(), 'chat config');
      expect(boots + savedStarts, 0);
    });

    testWidgets('create and replace require separate confirmations', (
      tester,
    ) async {
      session = controller();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [volunteerSessionProvider.overrideWithValue(session)],
          child: const MaterialApp(
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(child: VolunteerRelayTile()),
            ),
          ),
        ),
      );
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.text('Temporary relay'));
      await tap(find.byType(SwitchListTile));
      expect(builds, 0);
      await tap(find.text('Create and use'));
      expect(builds, 1);
      final rotate = find.text('Replace relay identity');
      await tap(rotate);
      await tap(find.text('Cancel'));
      expect(builds, 1);
      await tap(rotate);
      await tap(
        find.descendant(of: find.byType(FilledButton), matching: rotate),
      );
      expect(await storage.loadVolunteerConfig(device), 'test relay 2');
      expect(boots + savedStarts, 0);
    });
  });

  testWidgets('preview requires explicit confirmation', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [volunteerSessionProvider.overrideWithValue(session)],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(child: VolunteerRelayTile()),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Temporary relay'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
      isFalse,
    );
    await tester.enterText(find.byType(TextField), link().toUri());
    await tester.pumpAndSettle();
    expect(joins, 0);
    expect(boots, 0);
    final connect = find.text('Connect to this relay');
    await tester.ensureVisible(connect);
    await tester.tap(connect);
    await tester.pumpAndSettle();
    expect(
      find.text('Connected to the verified temporary relay.'),
      findsOneWidget,
    );
    expect(joins, 1);
    check = (_) async => throw StateError('peer table unavailable');
    await tester.ensureVisible(connect);
    await tester.tap(connect);
    await tester.pumpAndSettle();
    expect(
      find.text('Connected to the verified temporary relay.'),
      findsNothing,
    );
    expect(find.textContaining('Connection unconfirmed'), findsOneWidget);
    expect(joins, 2);
  });
}
