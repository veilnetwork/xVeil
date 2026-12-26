import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:xveil/features/settings/devices_screen.dart';
import 'package:xveil/features/storage/cloud_storage_screen.dart';
import 'package:xveil/state/cloud_service.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/transport/nostr_device_code.dart';
import 'package:xveil/state/nostr_chat.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/data/node/device_delegation_health.dart';
import 'package:xveil/state/device_delegation_health.dart';
import 'package:xveil/state/app_controller.dart' show sessionWorkIdentityProvider;
import 'package:xveil/domain/group.dart';
import 'package:xveil/domain/group_message.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/group_service_providers.dart';
import 'package:xveil/state/messaging_providers.dart';
import 'package:xveil/state/providers.dart';

import 'support/fake_hv_container.dart';

void main() {
  _devicesRowActions();
  _devicesUnlinkOffer();
  testWidgets('a failing roster cannot hide an expired credential and its renewal',
      (tester) async {
    final storage = FakeHvContainer().storage(); // locked: reading it fails
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          singleSpaceStorageProvider.overrideWithValue(storage),
          sessionWorkIdentityProvider.overrideWithValue(NodeId(Uint8List(32))),
          groupServiceProvider.overrideWithValue(null),
          deviceDelegationHealthProvider.overrideWithValue((
            state: DeviceDelegationState.expired,
            validUntilUnix: 1,
          )),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: DevicesScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final l = AppL10n.of(tester.element(find.byType(DevicesScreen)));
    expect(find.text(l.deviceDelegationExpiredHeadline), findsOneWidget);
    expect(find.text(l.devicesRenewNow), findsOneWidget);
    expect(find.text(l.devicesNoGroup), findsNothing);
    expect(find.text(l.devicesRosterUnavailable), findsOneWidget);
  });
  testWidgets(
    'shows both guided roles and disables them before node readiness',
    (tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: DevicesScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(DevicesScreen)));
      expect(find.text(l.settingsDevices), findsOneWidget);
      expect(find.text(l.devicesNoGroup), findsOneWidget);
      expect(find.text(l.devicesLinkNew), findsOneWidget);
      expect(find.text(l.devicesJoinExisting), findsOneWidget);
      expect(find.text(l.devicesRecoverySection), findsOneWidget);
      expect(find.text(l.devicesCreateRecovery), findsOneWidget);
      expect(find.text(l.devicesRecover), findsOneWidget);
      final source = tester.widget<ListTile>(
        find.widgetWithText(ListTile, l.devicesLinkNew),
      );
      final target = tester.widget<ListTile>(
        find.widgetWithText(ListTile, l.devicesJoinExisting),
      );
      expect(source.enabled, isFalse);
      expect(target.enabled, isFalse);
      expect(
        tester
            .widget<ListTile>(
              find.widgetWithText(ListTile, l.devicesCreateRecovery),
            )
            .enabled,
        isFalse,
      );
      expect(
        tester
            .widget<ListTile>(find.widgetWithText(ListTile, l.devicesRecover))
            .enabled,
        isFalse,
      );
    },
  );

  group('the onboarding hand-off opens the join sheet', () {
    // The gate itself, not the sheet: opening the real sheet needs a live
    // RealVeilStack (private constructor, real node) so the positive case is
    // out of reach here. Asserting "no sheet appears" through the widget is
    // NOT a substitute — it passes just as happily with the readiness check
    // deleted, because the resulting premature call dies silently at
    // _showTarget's own null guard. Only the gate can tell the two apart.

    test('waits for the node rather than burning its one shot', () {
      expect(
        shouldOpenJoinSheet(autoJoin: true, ready: false, alreadyOpened: false),
        isFalse,
        reason: 'firing before the node is up opens nothing and never retries',
      );
      expect(
        shouldOpenJoinSheet(autoJoin: true, ready: true, alreadyOpened: false),
        isTrue,
        reason: 'once the node is up the hand-off must actually fire, or the '
            'link path dead-ends on a list the user did not ask for',
      );
    });

    test('fires once, and only for the hand-off', () {
      expect(
        shouldOpenJoinSheet(autoJoin: true, ready: true, alreadyOpened: true),
        isFalse,
        reason: 'a sheet the user closed must stay closed',
      );
      expect(
        shouldOpenJoinSheet(autoJoin: false, ready: true, alreadyOpened: false),
        isFalse,
        reason: 'reaching Devices from Settings must not pop a join sheet',
      );
    });
  });

  testWidgets('a not-ready hand-off leaves a usable screen', (tester) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: DevicesScreen(autoJoin: true),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final l = AppL10n.of(tester.element(find.byType(DevicesScreen)));
    expect(
      find.byType(BottomSheet),
      findsNothing,
      reason: 'no node yet — there is nothing to show a join QR from',
    );
    // Still the plain list, not a wedged or blank screen.
    expect(find.text(l.devicesJoinExisting), findsOneWidget);
    expect(
      tester
          .widget<ListTile>(find.widgetWithText(ListTile, l.devicesJoinExisting))
          .enabled,
      isFalse,
    );
  });
}

NodeId _id(int seed) => NodeId(Uint8List.fromList(List.filled(32, seed)));

/// Only what the device group needs to sign and verify. `noSuchMethod` covers
/// the rest of the interface rather than three hundred lines of stubs; a path
/// that reaches one of them fails loudly instead of quietly returning null.
class _Signer implements GroupSigner {
  _Signer(this._self);
  final NodeId _self;

  @override
  NodeId get selfId => _self;
  @override
  Uint8List get selfPubKey => _self.bytes;
  @override
  ControlEntry signControl(ControlEntry u) =>
      u.withSignature(Uint8List(64), u.author.bytes);
  @override
  GroupMessage signMessage(GroupMessage u) =>
      u.withSignature(Uint8List(64), u.author.bytes);
  @override
  bool verifyControl(ControlEntry e) =>
      e.signature.length == 64 && e.authorPubKey.length == 32;
  @override
  bool verifyControlAt(ControlEntry e, int atUnixSecs) => verifyControl(e);
  @override
  bool verifyMessage(GroupMessage m) =>
      m.signature.length == 64 && m.authorPubKey.length == 32;

  @override
  SpaceManifest signSpaceManifest(SpaceManifest value) =>
      value.withSignature(_sig(selfPubKey, value.canonicalBytes()));
  @override
  bool verifySpaceManifest(SpaceManifest value) =>
      value.owner == NodeId(Uint8List.fromList(value.genesisPubKey)) &&
      _same(_sig(value.genesisPubKey, value.canonicalBytes()), value.signature);

  @override
  bool verifySovereign({
    required String algorithm,
    required NodeId nodeId,
    required Uint8List publicKey,
    required Uint8List message,
    required Uint8List signature,
  }) =>
      algorithm == 'ed25519' &&
      nodeId == NodeId(Uint8List.fromList(publicKey)) &&
      _same(_sig(publicKey, message), signature);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not part of this '
          'screen\'s path — add it deliberately if that changes');
}

Uint8List _sig(Uint8List publicKey, Uint8List message) {
  final digest = sha256.convert([...publicKey, ...message]).bytes;
  return Uint8List.fromList([...digest, ...digest]);
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// The owner's sovereign key, as far as linking a device needs one.
class _Sovereign implements SovereignGroupSigner {
  _Sovereign(this.nodeId);
  @override
  final NodeId nodeId;
  @override
  String get algorithm => 'ed25519';
  @override
  Uint8List get publicKey => Uint8List.fromList(nodeId.bytes);
  @override
  Uint8List sign(Uint8List message) => _sig(publicKey, message);
  @override
  void close() {}
}

void _devicesUnlinkOffer() {
  group('a device silent for a month is offered for unlinking', () {
    Future<(AppL10n, NodeId)> pumpWithSilence(
      WidgetTester tester,
      Duration silence,
    ) async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final svc = GroupService(storage, _Signer(_id(1)));
      addTearDown(svc.dispose);
      final bob = _id(3);
      expect(await svc.linkDevice(bob, sovereign: _Sovereign(_id(9))), isTrue);
      // What the durable queue stores about a device it has had frames for
      // and never heard: since when it has been waiting.
      final since = DateTime.now().subtract(silence).millisecondsSinceEpoch;
      await storage.putSetting('peer_probe:${bob.hex}', '$since,');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            groupServiceProvider.overrideWithValue(svc),
            storageProvider.overrideWithValue(storage as Storage),
          ],
          child: MaterialApp(
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: const DevicesScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return (AppL10n.of(tester.element(find.byType(DevicesScreen))), bob);
    }

    testWidgets('with the action on it', (tester) async {
      final (l, bob) = await pumpWithSilence(
        tester,
        const Duration(days: 40),
      );
      final card = find.byKey(ValueKey('unlink-offer-${bob.hex}'));
      expect(card, findsOneWidget);
      expect(
        find.descendant(
          of: card,
          matching: find.text(l.devicesUnlinkOfferTitle(bob.short)),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: card,
          matching: find.widgetWithText(TextButton, l.devicesUnlinkAction),
        ),
        findsOneWidget,
        reason: 'an offer with nothing to press is a notice, not an offer',
      );
    });

    testWidgets('and not after a week', (tester) async {
      final (_, bob) = await pumpWithSilence(tester, const Duration(days: 7));
      expect(find.byKey(ValueKey('unlink-offer-${bob.hex}')), findsNothing);
    });
  });
}

void _devicesRowActions() {
  group('a linked device is something you can ask for data', () {
    testWidgets('last seen updates while the devices screen stays open', (
      tester,
    ) async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final svc = GroupService(storage, _Signer(_id(1)));
      addTearDown(svc.dispose);
      final bob = _id(3);
      expect(await svc.linkDevice(bob, sovereign: _Sovereign(_id(9))), isTrue);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            groupServiceProvider.overrideWithValue(svc),
            storageProvider.overrideWithValue(storage as Storage),
          ],
          child: const MaterialApp(
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: DevicesScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(DevicesScreen)));
      expect(find.text('${bob.short} · ${l.devicesNeverSeen}'), findsOneWidget);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(DevicesScreen)),
      );
      await container.read(messagingServiceProvider).notePeerSeen(bob);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text('${bob.short} · ${l.devicesNeverSeen}'), findsNothing);
      expect(
        find.textContaining('${bob.short} · ${l.devicesLastSeen('')}'),
        findsOneWidget,
      );
    });

    testWidgets('device menu shares only signed addresses via Nostr', (tester) async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final owner = _id(1);
      final svc = GroupService(storage, _Signer(owner));
      addTearDown(svc.dispose);
      final bob = _id(3);
      expect(
        await svc.linkDevice(bob, sovereign: _Sovereign(_id(9))),
        isTrue,
        reason: 'the premise: a device was linked',
      );

      // No saved bootstrap invite. The physical key still comes from
      // the running transport and must not offer actions against itself.
      svc.myDeviceReader = () async => owner;
      final chats = _DeviceChats();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            nostrChatsProvider.overrideWithValue(chats),
            groupServiceProvider.overrideWithValue(svc),
            storageProvider.overrideWithValue(storage as Storage),
          ],
          child: MaterialApp(
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: const DevicesScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(DevicesScreen)));
      expect(find.text(l.devicesThisDevice), findsOneWidget);
      expect(find.byType(PopupMenuButton<String>), findsOneWidget);
      await tester.tap(find.descendant(
        of: find.widgetWithText(ListTile, bob.short),
        matching: find.byType(PopupMenuButton<String>),
      ).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.nostrDeviceTitle));
      await tester.pumpAndSettle();
      expect(find.text(l.nostrChatGroups), findsNothing);
      expect(find.text(l.volTitle), findsNothing);
      expect(find.text(l.nostrDevicePrivacy), findsOneWidget);
      await tester.ensureVisible(find.text(l.nostrChatCreate));
      await tester.tap(find.text(l.nostrChatCreate));
      await tester.pumpAndSettle();
      final fields = find.descendant(
        of: find.byType(AlertDialog), matching: find.byType(TextField),
      );
      final secret = tester.widget<TextField>(fields.first);
      expect(secret.obscureText, isTrue);
      final code = secret.controller!.text;
      NostrDeviceCode.parse(code, chats.me, bob, chats.deviceId);
      expect(find.byType(QrImageView), findsNothing);
      await tester.ensureVisible(find.byIcon(Icons.qr_code));
      await tester.tap(find.byIcon(Icons.qr_code));
      await tester.pumpAndSettle();
      expect(find.byType(QrImageView), findsOneWidget);
      await tester.enterText(fields.last, 'wss://relay.example');
      await tester.tap(find.text(l.nostrDeviceAllow));
      await tester.pumpAndSettle();
      expect(chats.saved, (
        code: code, urls: 'wss://relay.example', alongsideRelays: false,
        endpoints: true, groups: false,
      ));
    });

    for (final locale in AppL10n.supportedLocales) {
      testWidgets('cloud sync routes open linked devices ($locale)', (
        tester,
      ) async {
        await tester.binding.setSurfaceSize(const Size(360, 740));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final storage = FakeHvContainer().storage();
        await storage.open(password: 'pw', createIfMissing: true);
        final svc = GroupService(storage, _Signer(_id(1)));
        final peer = _id(3);
        expect(await svc.linkDevice(peer, sovereign: _Sovereign(_id(9))), isTrue);
        final content = StreamController<String>.broadcast();
        final cloud = CloudService(
          storage,
          GroupCloudSyncPort(svc),
          contentReceived: content.stream,
          integrityChecks: false,
        );
        await cloud.start();
        final router = GoRouter(
          routes: [
            GoRoute(path: '/', builder: (_, _) => const CloudStorageScreen()),
            GoRoute(
              path: '/settings/devices',
              builder: (_, _) => const DevicesScreen(),
            ),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              storageProvider.overrideWithValue(storage as Storage),
              groupServiceProvider.overrideWithValue(svc),
              cloudServiceProvider.overrideWithValue(cloud),
            ],
            child: MaterialApp.router(
              locale: locale,
              localizationsDelegates: AppL10n.localizationsDelegates,
              supportedLocales: AppL10n.supportedLocales,
              routerConfig: router,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final l = AppL10n.of(tester.element(find.byType(CloudStorageScreen)));
        await tester.tap(find.byKey(const ValueKey('cloud-menu')));
        await tester.pumpAndSettle();
        final settings = find.byKey(const ValueKey('cloud-settings'));
        await tester.ensureVisible(settings);
        await tester.tap(settings);
        await tester.pumpAndSettle();
        expect(find.text(l.cloudSyncRouteHint), findsOneWidget);
        final routes = find.byKey(const ValueKey('cloud-sync-routes'));
        await tester.ensureVisible(routes);
        await tester.tap(routes);
        await tester.pumpAndSettle();
        expect(find.byType(DevicesScreen), findsOneWidget);
        expect(find.text(l.cloudSyncRouteHint), findsNothing);
        final menu = find.descendant(
          of: find.widgetWithText(ListTile, peer.short),
          matching: find.byType(PopupMenuButton<String>),
        );
        await tester.ensureVisible(menu);
        await tester.tap(menu);
        await tester.pumpAndSettle();
        expect(find.text(l.deviceRouteTitle), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        // Stream cancellation can resume outside the widget clock. Drain
        // both queues before disposing the device group and backing store.
        var closed = false;
        final closing = cloud.close().then((_) => closed = true);
        for (var i = 0; i < 10 && !closed; i++) {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump();
        }
        expect(closed, isTrue);
        await closing;
        await content.close();
        await svc.dispose();
        await storage.close();
      });
    }

    testWidgets('its row offers to fetch its data', (tester) async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final owner = _id(1);
      final svc = GroupService(storage, _Signer(owner));
      addTearDown(svc.dispose);
      final bob = _id(3);
      expect(
        await svc.linkDevice(bob, sovereign: _Sovereign(_id(9))),
        isTrue,
        reason: 'the premise: a device was linked',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            groupServiceProvider.overrideWithValue(svc),
            storageProvider.overrideWithValue(storage as Storage),
          ],
          child: MaterialApp(
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: const DevicesScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(DevicesScreen)));
      expect(
        find.text(l.settingsDevices),
        findsOneWidget,
        reason: 'the premise: the screen renders with a group service',
      );
      expect(
        find.text(l.devicesNoGroup),
        findsNothing,
        reason: 'the premise: this identity HAS a device group',
      );

      // The linked device has a row, and its row has a menu.
      expect(
        find.widgetWithText(ListTile, bob.short),
        findsWidgets,
        reason: 'a linked device with no row is a device nobody can act on',
      );
      expect(
        find.widgetWithText(ListTile, owner.short),
        findsNothing,
        reason: 'the identity alias in the control log is not another device',
      );
      expect(
        find.byType(PopupMenuButton<String>),
        findsWidgets,
        reason: 'the row offers nothing at all',
      );

      // And the menu offers to fetch that device's data. THIS is the half a
      // wire test cannot reach: the request machinery was verified end to end
      // on the stand while the screen could still have offered no way in.
      await tester.tap(find.byType(PopupMenuButton<String>).first);
      await tester.pumpAndSettle();
      expect(find.text(l.deviceRouteTitle), findsOneWidget);
      expect(
        find.text(l.devicesPullHistory),
        findsOneWidget,
        reason:
            'the feature exists on the wire and nowhere a person can press',
      );
    });
  });
}

class _DeviceChats extends Fake implements NostrChats {
  @override
  NodeId get me => _id(9);
  @override
  NodeId get deviceId => _id(1);
  @override
  Future<bool> get ready async => true;
  @override
  bool isDeviceRoute(NodeId peer) => false;
  @override
  NostrChatSettings? settings(NodeId peer) => null;
  NostrChatSettings? saved;
  @override
  Future<bool> saveDevice(NodeId peer, NostrChatSettings config) async {
    expect(peer, _id(3));
    saved = config;
    return true;
  }
}
