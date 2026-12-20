import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/volunteer_relay.dart';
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

class _Lease implements RelayLease {
  @override
  final invite = link();
  @override
  bool stopping = false;
  @override
  Future<void> stop() async {
    stopping = true;
  }
}

void main() {
  final ip = InternetAddress('192.168.3.8');
  late bool plugged, online;
  late _Lease lease;
  late VolunteerSession session;
  late int joins, boots;
  Completer<void>? gate;
  late bool Function() permitted;
  Duration elapsed = Duration.zero;
  setUp(() {
    lease = _Lease();
    gate = null;
    joins = boots = 0;
    plugged = true;
    online = false;
    elapsed = Duration.zero;
    session = VolunteerSession(
      power: () async => plugged,
      regular: () async => online,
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
  testWidgets('waits for continuous recovery', (tester) async {
    await start(tester);
    online = true;
    await tick(tester);
    expect(session.phase, VolunteerPhase.returning);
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
    await tester.enterText(find.byType(TextField), link().toUri());
    await tester.pumpAndSettle();
    expect(joins, 0);
    expect(boots, 0);
    final connect = find.text('Connect to this relay');
    await tester.ensureVisible(connect);
    await tester.tap(connect);
    await tester.pumpAndSettle();
    expect(joins, 1);
  });
}
