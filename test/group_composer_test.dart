import 'dart:async';
import 'dart:typed_data';

import 'package:xveil/features/groups/group_tile.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/state/hosted_calls.dart';
import 'package:xveil/state/multi_identity_session.dart';
import 'package:xveil/state/notifications.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/data/transport/fail_closed_transport.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/transport/veil_mailbox.dart';
import 'package:xveil/domain/clear_policy.dart';
import 'package:xveil/domain/clear_request.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/domain/group_call.dart';
import 'package:xveil/domain/group_content.dart';
import 'package:xveil/domain/group_message.dart';
import 'package:xveil/domain/group_reaction.dart';
import 'package:xveil/domain/space_post.dart';
import 'package:xveil/domain/space_channel.dart';
import 'package:xveil/domain/space_retention.dart';
import 'package:xveil/features/calls/group_call_overlay.dart';
import 'package:xveil/features/groups/group_chat_screen.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/call_slot.dart';
import 'package:xveil/state/group_call_service.dart';
import 'package:xveil/state/group_service_providers.dart';
import 'package:xveil/state/group_epoch_service.dart';
import 'package:xveil/state/media_ffi.dart';
import 'package:xveil/state/providers.dart';

import 'support/fake_hv_container.dart';
import 'package:xveil/domain/space_moderation.dart';

class _Signer implements GroupSigner {
  _Signer(this.selfId);

  @override
  final NodeId selfId;

  @override
  Uint8List get selfPubKey => selfId.bytes;

  @override
  SpaceManifest signSpaceManifest(SpaceManifest value) =>
      value.withSignature(Uint8List(64));

  @override
  ControlEntry signControl(ControlEntry value) =>
      value.withSignature(Uint8List(64), value.author.bytes);

  @override
  GroupMessage signMessage(GroupMessage value) =>
      value.withSignature(Uint8List(64), value.author.bytes);

  @override
  GroupReaction signReaction(GroupReaction value) =>
      value.withSignature(Uint8List(64), value.author.bytes);

  @override
  SpacePost signPost(SpacePost value) =>
      value.withSignature(Uint8List(64), value.author.bytes);

  @override
  GroupContentRequest signContentRequest(GroupContentRequest value) =>
      value.withSignature(Uint8List(64), value.requester.bytes);

  @override
  GroupCallSignal signCallSignal(GroupCallSignal value) =>
      value.withSignature(Uint8List(64), value.author.bytes);
  @override
  SpaceModerationAppeal signModerationAppeal(SpaceModerationAppeal value) =>
      value.withSignature(Uint8List(64), value.appellant.bytes);
  @override
  SpaceModerationAppealDecision signModerationAppealDecision(
    SpaceModerationAppealDecision value,
  ) => value.withSignature(Uint8List(64), value.reviewer.bytes);

  @override
  bool verifyControl(ControlEntry value) => true;
  @override
  bool verifyControlAt(ControlEntry value, int atUnixSecs) =>
      verifyControl(value);

  @override
  bool verifyMessage(GroupMessage value) => true;

  @override
  bool verifyReaction(GroupReaction value) => true;

  @override
  bool verifyPost(SpacePost value) => true;

  @override
  bool verifyContentRequest(GroupContentRequest value) => true;

  @override
  bool verifyCallSignal(GroupCallSignal value) => true;
  @override
  bool verifyModerationAppeal(SpaceModerationAppeal value) => true;
  @override
  bool verifyModerationAppealDecision(SpaceModerationAppealDecision value) =>
      true;

  @override
  bool verifySpaceManifest(SpaceManifest value) => value.signature.length == 64;

  @override
  ({Uint8List signature, Uint8List publicKey}) signDetached(
    Uint8List message,
  ) => (signature: Uint8List(64), publicKey: selfPubKey);

  @override
  bool verifyDetached({
    required NodeId signer,
    required Uint8List publicKey,
    required Uint8List message,
    required Uint8List signature,
  }) =>
      signer == NodeId(Uint8List.fromList(publicKey)) &&
      signature.length == 64 &&
      publicKey.length == 32;

  @override
  bool verifySovereign({
    required String algorithm,
    required NodeId nodeId,
    required Uint8List publicKey,
    required Uint8List message,
    required Uint8List signature,
  }) => true;
}

class _CallTestApp extends AppController {
  @override
  AppState build() => const AppState(AppPhase.ready);
}

class _TwoAccounts extends Fake implements MultiIdentitySession {
  _TwoAccounts(this.stores);
  final Map<String, Storage> stores;
  final wires = <String, MessagingService>{};
  @override
  List<String> get labels => stores.keys.toList();
  @override
  Storage? storageFor(String label) => stores[label];
  @override
  MessagingService? messagingFor(String label) => wires[label];
}

class _SwitchingApp extends _CallTestApp {
  @override
  Future<void> switchIdentity(String label) async {
    ref.read(opaqueNotificationPayloadsProvider).clear();
    ref.read(activeIdentityProvider.notifier).state = label;
  }
}

// The messaging lanes are created in the widget test's fake clock. Drain
// them there too, before addTearDown runs outside that clock.
WidgetTesterCallback _withAccounts(
  Future<void> Function(WidgetTester, _TwoAccounts) run,
) {
  return (tester) async {
    final session = _TwoAccounts({
      'home': FakeHvContainer().storage(),
      'work': FakeHvContainer().storage(),
    });
    try {
      await run(tester, session);
    } finally {
      await tester.pumpWidget(const SizedBox());
      for (final service in session.wires.values) {
        await service.dispose();
      }
    }
  };
}

void main() {
  for (final channel in [false, true]) {
    testWidgets(
      '${channel ? "channel" : "group"} sender switch isolates drafts and sends under the selected account',
      _withAccounts((tester, session) async {
        final groups = <String, GroupService>{};
        final hosts = <String, HostedIdentity>{};
        for (final label in session.labels) {
          final store = session.stores[label]!;
          await store.open(password: 'pw', createIfMissing: true);
          final id = NodeId.fromHex((label == 'home' ? '1' : '2') * 64);
          final transport = FailClosedTransport();
          addTearDown(transport.dispose);
          session.wires[label] = MessagingService(transport, store);
          final svc = groups[label] = GroupService(store, _Signer(id));
          addTearDown(svc.dispose);
          final host = hosts[label] = HostedIdentity(
            label,
            id,
            ProviderContainer(
              overrides: [
                groupServiceProvider.overrideWithValue(svc),
                messagingServiceProvider.overrideWithValue(
                  session.wires[label]!,
                ),
                storageProvider.overrideWithValue(store),
              ],
            ),
          );
          addTearDown(host.dispose);
        }
        final home = groups['home']!;
        final work = groups['work']!;
        final id = channel
            ? await home.createSpace('Shared')
            : await home.createGroup('Shared');
        final channelId = channel
            ? (await home.channelsOf(id)).first.channelId
            : null;
        expect(
          await home.addControlOp(
            id,
            ControlOp.addMember,
            target: work.selfId,
            role: GroupRole.member,
          ),
          isTrue,
        );
        expect(
          await work.ingestSnapshot(
            home.snapshotJson((await home.load(id))!, recipient: work.selfId),
          ),
          isTrue,
        );
        final tap = Provider(
          (ref) =>
              (String token) => hostedNotificationRoute(ref, token),
        );
        final root = ProviderContainer(
          overrides: [
            sessionProvider.overrideWith((_) => session),
            activeIdentityProvider.overrideWith((_) => 'home'),
            appControllerProvider.overrideWith(_SwitchingApp.new),
            sessionWorkIdentityProvider.overrideWith(
              (ref) => groups[ref.watch(activeIdentityProvider)]!.selfId,
            ),
            groupServiceProvider.overrideWith(
              (ref) => groups[ref.watch(activeIdentityProvider)],
            ),
            hostedIdentitiesProvider.overrideWith((ref) {
              final active = ref.watch(activeIdentityProvider);
              return hosts.values.where((h) => h.label != active).toList();
            }),
          ],
        );
        addTearDown(root.dispose);
        if (!channel) {
          final members = {
            'home': (await home.listGroups()).single,
            'work': (await work.listGroups()).single,
          };
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: root,
              child: MaterialApp(
                localizationsDelegates: AppL10n.localizationsDelegates,
                supportedLocales: AppL10n.supportedLocales,
                home: Scaffold(
                  body: GroupTile(entry: members['home']!, members: members),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final tile = find.byType(GroupTile);
          final l = AppL10n.of(tester.element(tile));
          await tester.longPress(tile);
          await tester.pumpAndSettle();
          await tester.tap(find.text(l.spaceCallsTitle));
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('notification-policy-edit')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('notification-mute-none')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text(l.muteForever));
          await tester.pumpAndSettle();
          expect(await home.isGroupMuted(id), isTrue);
          expect(await work.isGroupMuted(id), isTrue);
          await work.setGroupMuted(id, false);
          expect(await work.isGroupMuted(id), isFalse);
          expect(await home.isGroupMuted(id), isTrue);
          await tester.longPress(tile);
          await tester.pumpAndSettle();
          await tester.tap(find.byIcon(Icons.restore));
          await tester.pumpAndSettle();
          expect(await work.isGroupMuted(id), isTrue);
          await tester.pumpWidget(const SizedBox());
          final tokens = root.read(opaqueNotificationPayloadsProvider);
          final token = tokens.mint('group:${id.hex}', owner: work.selfId.hex);
          expect(await root.read(tap)(token), '/group/${id.hex}');
          expect(root.read(activeIdentityProvider), 'work');
          expect(await root.read(tap)(token), isNull);
          await root
              .read(appControllerProvider.notifier)
              .switchIdentity('home');
        }
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: root,
            child: MaterialApp(
              localizationsDelegates: AppL10n.localizationsDelegates,
              supportedLocales: AppL10n.supportedLocales,
              home: GroupChatRoute(
                groupIdHex: id.hex,
                channelIdHex: channelId?.hex,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> select(String label) async {
          await tester.tap(find.byKey(const ValueKey('group-sender')));
          await tester.pumpAndSettle();
          await tester.tap(
            find.widgetWithText(CheckedPopupMenuItem<String>, label),
          );
          await tester.pumpAndSettle();
          expect(root.read(activeIdentityProvider), label);
        }

        final field = find.byType(TextField);
        await tester.enterText(field, 'private draft');
        await select('work');
        expect(tester.widget<TextField>(field).controller!.text, isEmpty);
        await tester.enterText(field, 'work message');
        await tester.pump();
        await tester.tap(find.byIcon(Icons.send));
        await tester.pumpAndSettle();
        expect(
          (await work.messagesOf(id, channelId: channelId)).single.author,
          work.selfId,
        );
        expect(await home.messagesOf(id, channelId: channelId), isEmpty);
        await select('home');
        expect(
          tester.widget<TextField>(field).controller!.text,
          'private draft',
        );
        await tester.tap(find.byIcon(Icons.send));
        await tester.pumpAndSettle();
        expect(
          (await home.messagesOf(id, channelId: channelId)).single.author,
          home.selfId,
        );
        expect(
          (await work.messagesOf(id, channelId: channelId)).single.author,
          work.selfId,
        );
      }),
    );
  }

  // The composer contract below is the one for a build that HAS a call media
  // engine, and that is now a thing worth saying out loud: the mic and
  // video-note buttons are wired to `callMediaAvailableProvider`, and a test
  // binary carries no libveil_media, so without this both tests would be
  // asserting the shape of a build nobody ships. The last test in this file
  // asserts the other shape.
  setUp(() => VeilMediaNative.debugForceAvailable = true);
  tearDown(() {
    VeilMediaNative.debugForceAvailable = null;
    VeilMediaNative.forgetProbe();
  });

  testWidgets('a rejected group write can retry without duplicating a post', (
    tester,
  ) async {
    final storage = FaultedGroupPublicationStorage();
    await storage.open(password: 'pw', createIfMissing: true);
    var failFanout = false;
    var failedFanoutAttempts = 0;
    final service = GroupService(
      storage,
      _Signer(NodeId(Uint8List(32))),
      send: (_, _, _) async {
        if (!failFanout) return;
        failedFanoutAttempts++;
        throw StateError('group fanout failed');
      },
    );
    final groupId = await service.createGroup('Composer fault test');
    expect(
      await service.addControlOp(
        groupId,
        ControlOp.addMember,
        target: NodeId.fromHex('8' * 64),
        role: GroupRole.member,
      ),
      isTrue,
    );
    final held = Completer<void>();
    var attempts = 0;
    storage.beforePublication = () async {
      attempts++;
      await held.future;
      throw StateError('group header write refused');
    };
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageProvider.overrideWithValue(storage),
            groupServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: GroupChatScreen(groupIdHex: groupId.hex),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      final send = find.byIcon(Icons.send);
      await tester.enterText(field, 'keep this group draft');
      await tester.pump();
      await tester.tap(send);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      held.complete();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(attempts, 1);
      expect(await service.messagesOf(groupId), isEmpty);
      expect(find.text('keep this group draft'), findsOneWidget);

      storage.beforePublication = null;
      storage.losePublicationReply = true;
      failFanout = true;
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(failedFanoutAttempts, 1);
      expect(tester.widget<TextField>(field).controller?.text, isEmpty);
      expect((await service.messagesOf(groupId)).map((row) => row.body), [
        'keep this group draft',
      ]);
    } finally {
      if (!held.isCompleted) held.complete();
      await tester.pumpWidget(const SizedBox.shrink());
      await service.dispose();
      await storage.close();
    }
  });

  /// The owner's disappearing window, from the app bar down to the signed
  /// control row. The wiring is thin, which is exactly why it deserves a test:
  /// a menu item that opens nothing, or a choice that repaints without signing
  /// anything, looks identical to a working one.
  testWidgets('the owner sets the group window from the app bar', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final self = NodeId(Uint8List.fromList(List<int>.filled(32, 21)));
    final service = GroupService(storage, _Signer(self));
    addTearDown(service.dispose);
    final groupId = await service.createGroup('Kitchen');

    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageProvider.overrideWithValue(storage),
          groupServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: GroupChatScreen(groupIdHex: groupId.hex),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('group-owner-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-disappearing')));
    await tester.pumpAndSettle();

    // Five minutes, by the same key the picker builds from the preset list.
    await tester.tap(find.byKey(const ValueKey('group-disappearing-5')));
    await tester.pumpAndSettle();

    final policy = await service.spaceRetentionPolicyOf(groupId);
    expect(policy?.mode, SpaceRetentionMode.deleteAfter);
    expect(policy?.retentionMs, const Duration(minutes: 5).inMilliseconds);
    expect(
      policy?.physicalDeletionGraceMs,
      0,
      reason: 'a five-minute window may not leave ciphertext for a week',
    );
    expect(
      (await service.load(
        groupId,
      ))!.control.where((entry) => entry.op == ControlOp.setRetention),
      hasLength(1),
      reason: 'one signed row, not a local preference',
    );
  });

  /// The read window, end to end: menu -> picker -> a signed revision that
  /// KEEPS the deletion half. A picker that rebuilt the policy from scratch
  /// would turn "hide after five minutes" into "and stop deleting", silently.
  testWidgets('the owner sets hide-after-read without losing deletion', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final self = NodeId(Uint8List.fromList(List<int>.filled(32, 24)));
    final service = GroupService(storage, _Signer(self));
    addTearDown(service.dispose);
    final groupId = await service.createGroup('Kitchen');
    expect(
      await service.setSpaceRetentionPolicy(
        groupId,
        SpaceRetentionPolicy.forWindow(const Duration(minutes: 30)),
      ),
      isTrue,
      reason: 'a deletion window is already in force before the test starts',
    );

    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageProvider.overrideWithValue(storage),
          groupServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: GroupChatScreen(groupIdHex: groupId.hex),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('group-owner-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-hide-after-read')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-hide-read-5')));
    await tester.pumpAndSettle();

    final policy = await service.spaceRetentionPolicyOf(groupId);
    expect(policy?.hideAfterReadMs, const Duration(minutes: 5).inMilliseconds);
    expect(
      policy?.retentionMs,
      const Duration(minutes: 30).inMilliseconds,
      reason: 'the deletion half must survive the read-half edit',
    );
  });

  /// A member gets the menu too now — the LOCAL ceiling is a display
  /// preference, not a group operation — but only the local item.
  testWidgets('a member sets a local ceiling and sees no owner items', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final owner = NodeId(Uint8List.fromList(List<int>.filled(32, 25)));
    final member = NodeId(Uint8List.fromList(List<int>.filled(32, 26)));
    final ownerSvc = GroupService(storage, _Signer(owner));
    addTearDown(ownerSvc.dispose);
    final groupId = await ownerSvc.createGroup('Kitchen');
    expect(
      await ownerSvc.addControlOp(
        groupId,
        ControlOp.addMember,
        target: member,
        role: GroupRole.member,
      ),
      isTrue,
    );
    final memberSvc = GroupService(storage, _Signer(member));
    addTearDown(memberSvc.dispose);

    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageProvider.overrideWithValue(storage),
          groupServiceProvider.overrideWithValue(memberSvc),
        ],
        child: MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: GroupChatScreen(groupIdHex: groupId.hex),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('group-owner-menu')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('group-disappearing')), findsNothing);
    expect(find.byKey(const ValueKey('group-hide-after-read')), findsNothing);
    expect(
      find.byKey(const ValueKey('group-convert-to-community')),
      findsNothing,
    );

    await tester.tap(find.byKey(const ValueKey('group-hide-after-read-local')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-hide-read-1')));
    await tester.pumpAndSettle();

    expect(
      await memberSvc.localSpaceHideAfterReadMs(groupId),
      const Duration(minutes: 1).inMilliseconds,
    );
    expect(
      (await ownerSvc.load(
        groupId,
      ))!.control.where((entry) => entry.op == ControlOp.setRetention),
      isEmpty,
      reason: 'a local ceiling writes no signed row at all',
    );
  });

  /// The menu is for members now (the local ceiling lives there), so the line
  /// that still needs pinning moved: someone who is not in the group at all
  /// must not be offered any of it.
  testWidgets('a non-member is not offered the menu', (tester) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final owner = NodeId(Uint8List.fromList(List<int>.filled(32, 22)));
    final member = NodeId(Uint8List.fromList(List<int>.filled(32, 23)));
    final ownerSvc = GroupService(storage, _Signer(owner));
    addTearDown(ownerSvc.dispose);
    final groupId = await ownerSvc.createGroup('Kitchen');
    // Deliberately NOT added to the group: `member` here is a stranger.
    final memberSvc = GroupService(storage, _Signer(member));
    addTearDown(memberSvc.dispose);

    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageProvider.overrideWithValue(storage),
          groupServiceProvider.overrideWithValue(memberSvc),
        ],
        child: MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: GroupChatScreen(groupIdHex: groupId.hex),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('group-owner-menu')), findsNothing);
  });

  testWidgets('group chat uses the same unified composer contract', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final self = NodeId(Uint8List.fromList(List<int>.filled(32, 7)));
    final service = GroupService(storage, _Signer(self));
    addTearDown(service.dispose);
    final groupId = await service.createGroup('Composer test');

    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageProvider.overrideWithValue(storage),
          groupServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: GroupChatScreen(groupIdHex: groupId.hex),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('group-sync-settings')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('group-sync-settings')));
    await tester.pumpAndSettle();
    expect(find.text('Neighbours: 5'), findsOneWidget);
    final slider = tester.widget<Slider>(
      find.byKey(const ValueKey('group-sync-neighbors-slider')),
    );
    slider.onChanged!(8);
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(await service.groupSyncNeighborCount(groupId), 8);

    expect(
      find.byKey(const ValueKey('group-message-composer')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('composer-attachment-button')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('composer-format-button')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('composer-expression-button')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('composer-video-note')), findsOneWidget);
    expect(find.byKey(const ValueKey('composer-voice-note')), findsOneWidget);
    expect(
      find.byIcon(Icons.image_outlined),
      findsNothing,
      reason: 'the old permanent group image button must be gone',
    );

    await tester.tap(find.byKey(const ValueKey('composer-expression-button')));
    await tester.pumpAndSettle();
    expect(find.text('Emoji'), findsOneWidget);
    expect(find.text('Stickers'), findsOneWidget);
    expect(find.text('GIF'), findsOneWidget);
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();

    final field = find.byType(TextField).first;
    await tester.enterText(field, 'hello');
    await tester.pump();
    expect(find.byIcon(Icons.send), findsOneWidget);
    expect(find.byKey(const ValueKey('composer-video-note')), findsNothing);
    expect(find.byKey(const ValueKey('composer-voice-note')), findsNothing);

    await tester.enterText(field, '');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('composer-attachment-button')));
    await tester.pumpAndSettle();
    expect(find.text('Camera'), findsOneWidget);
    expect(find.text('Upload photo'), findsOneWidget);
    expect(find.text('Upload video'), findsOneWidget);
    expect(find.text('Upload file'), findsOneWidget);
    expect(find.text('Poll'), findsOneWidget);
    expect(find.text('Location'), findsOneWidget);
  });

  testWidgets('restricted channel keeps protected media composer actions', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final self = NodeId(Uint8List.fromList(List<int>.filled(32, 8)));
    final service = GroupService(
      storage,
      _Signer(self),
      epochService: GroupEpochService(
        LoopbackMailboxCrypto(senderForOpen: self),
      ),
    );
    addTearDown(service.dispose);
    final spaceId = await service.createSpace('Protected composer');
    final channelId = await service.createChannel(
      spaceId,
      name: 'Private media',
      kind: SpaceChannelKind.text,
      access: SpaceChannelAccess.restricted,
      members: const [],
    );
    expect(channelId, isNotNull);
    expect(
      await service.postMessage(
        spaceId,
        'private reaction target',
        channelId: channelId,
        broadcast: false,
      ),
      isTrue,
    );

    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageProvider.overrideWithValue(storage),
          groupServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: GroupChatScreen(
            groupIdHex: spaceId.hex,
            channelIdHex: channelId!.hex,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('composer-attachment-button')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('composer-video-note')), findsOneWidget);
    expect(find.byKey(const ValueKey('composer-voice-note')), findsOneWidget);
    await tester.longPress(find.text('private reaction target'));
    await tester.pumpAndSettle();
    expect(find.text('👍'), findsOneWidget);
    await tester.tap(find.text('👍'));
    await tester.pumpAndSettle();
    final target = (await service.messagesOf(
      spaceId,
      channelId: channelId,
    )).single;
    expect((await service.reactionsOf(spaceId))[target.ref]?['👍'], [self]);
    expect((await service.load(spaceId))!.reactions.single.version, 7);
    await tester.tap(find.byKey(const ValueKey('composer-attachment-button')));
    await tester.pumpAndSettle();
    expect(find.text('Upload photo'), findsOneWidget);
    expect(find.text('Upload video'), findsOneWidget);
    expect(find.text('Upload file'), findsOneWidget);
  });

  // The other shape: a build assembled with no libveil_media, which the
  // desktop plugin CMake now allows on purpose. Recording is not offered
  // rather than offered and broken — the same answer the Transcribe
  // affordance gives without whisper. Everything else in the composer is
  // untouched, because nothing else needs the engine.
  testWidgets('with no media engine the composer offers no recording', (
    tester,
  ) async {
    VeilMediaNative.debugForceAvailable = false;
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final self = NodeId(Uint8List.fromList(List<int>.filled(32, 9)));
    final service = GroupService(storage, _Signer(self));
    addTearDown(service.dispose);
    final groupId = await service.createGroup('No engine here');

    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageProvider.overrideWithValue(storage),
          groupServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: GroupChatScreen(groupIdHex: groupId.hex),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('composer-video-note')), findsNothing);
    expect(find.byKey(const ValueKey('composer-voice-note')), findsNothing);
    // Starting a group call requires the same media engine.
    expect(find.byKey(const ValueKey('group-call-start-audio')), findsNothing);
    expect(find.byKey(const ValueKey('group-call-start-video')), findsNothing);
    // The rest of the composer is unaffected.
    expect(
      find.byKey(const ValueKey('group-message-composer')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('composer-attachment-button')),
      findsOneWidget,
    );
  });
  for (final scenario in [
    'admission',
    'busy',
    'releasing',
    'signal',
    'unsupported',
  ]) {
    testWidgets('group chat reports the call setup failure ($scenario)', (
      tester,
    ) async {
      final slot = CallSlot();
      final competing = scenario == 'busy' || scenario == 'releasing'
          ? slot.acquire(CallSlotOwner.direct)
          : null;
      if (scenario == 'releasing') slot.beginRelease(competing);
      // Keep the fake store, read-position queue and widget on one clock.
      // A real-zone future cannot drain via the widget's fake microtasks.
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final self = NodeId(Uint8List.fromList(List<int>.filled(32, 9)));
      final service = GroupService(storage, _Signer(self));
      final emptyStorage = FakeHvContainer().storage();
      await emptyStorage.open(password: 'pw', createIfMissing: true);
      final emptyGroups = GroupService(emptyStorage, _Signer(self));
      final calls = GroupCallService(
        scenario == 'signal' ? service : emptyGroups,
        callSlot: slot,
      );
      try {
        final groupId = await service.createGroup('Voice test');
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appControllerProvider.overrideWith(_CallTestApp.new),
              storageProvider.overrideWithValue(storage),
              groupServiceProvider.overrideWithValue(service),
              groupCallServiceProvider.overrideWithValue(calls),
              groupCallPlatformSupportedProvider.overrideWithValue(
                scenario != 'unsupported',
              ),
              callSlotProvider.overrideWithValue(slot),
            ],
            child: MaterialApp(
              localizationsDelegates: AppL10n.localizationsDelegates,
              supportedLocales: AppL10n.supportedLocales,
              home: GroupChatScreen(groupIdHex: groupId.hex),
              builder: (_, child) =>
                  Stack(children: [?child, const GroupCallOverlay()]),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (scenario == 'unsupported') {
          expect(
            find.byKey(const ValueKey('group-call-start-audio')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('group-call-start-video')),
            findsNothing,
          );
          await tester.tap(find.byKey(const ValueKey('group-call-unavailable')));
          expect(calls.current, isNull);
          expect(slot.owner, isNull);
        } else {
          await tester.tap(find.byKey(const ValueKey('group-call-start-audio')));
        }
        await tester.pumpAndSettle();
        expect(
          find.textContaining(switch (scenario) {
            'unsupported' => 'Group calls and voice channels are unavailable',
            'busy' => 'Another call is already active',
            'releasing' => 'xVeil is still releasing the microphone and camera',
            _ => 'Could not connect to the group call.',
          }),
          findsOneWidget,
        );
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await calls.dispose();
        await emptyGroups.dispose();
        await service.dispose();
        await emptyStorage.close();
        await storage.close();
        slot.release(competing);
      }
    });
  }

  // ERASING, from the menu a member actually has. The engine is pinned in
  // group_service_test; what is pinned here is that the menu reaches it, in
  // the order the person is told — erase here, THEN offer to ask.
  Future<(GroupService, GroupService, NodeId, List<String>)> erasable(
    WidgetTester tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final owner = NodeId(Uint8List.fromList(List<int>.filled(32, 41)));
    final member = NodeId(Uint8List.fromList(List<int>.filled(32, 42)));
    final ownerSvc = GroupService(storage, _Signer(owner));
    addTearDown(ownerSvc.dispose);
    final groupId = await ownerSvc.createGroup('Kitchen');
    await ownerSvc.addControlOp(
      groupId,
      ControlOp.addMember,
      target: member,
      role: GroupRole.member,
    );
    final asked = <String>[];
    final memberSvc = GroupService(
      storage,
      _Signer(member),
      // Only the clear requests: this sender also carries every post's delta.
      send: (peer, gid, json) async {
        if (json.contains('"creq"')) asked.add(json);
      },
    );
    addTearDown(memberSvc.dispose);
    expect(await ownerSvc.postMessage(groupId, 'from the owner'), isTrue);
    expect(await memberSvc.postMessage(groupId, 'mine one'), isTrue);
    expect(await memberSvc.postMessage(groupId, 'mine two'), isTrue);

    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageProvider.overrideWithValue(storage),
          groupServiceProvider.overrideWithValue(memberSvc),
        ],
        child: MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: GroupChatScreen(groupIdHex: groupId.hex),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (memberSvc, ownerSvc, groupId, asked);
  }

  testWidgets('"remove my messages" erases mine, then asks only if told to', (
    tester,
  ) async {
    final (memberSvc, _, groupId, asked) = await erasable(tester);

    await tester.tap(find.byKey(const ValueKey('group-owner-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-remove-mine')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-remove-mine-confirm')));
    await tester.pumpAndSettle();

    // The offer comes AFTER the erase, which already happened.
    expect(find.byKey(const ValueKey('group-remove-mine-ask-yes')), findsOne);
    final left = [
      for (final m
          in await tester.runAsync(() => memberSvc.messagesOf(groupId)) ??
              const <GroupMessage>[])
        m.body,
    ];
    expect(left, ['from the owner']);
    expect(asked, isEmpty, reason: 'nobody is asked before the person says so');

    await tester.tap(find.byKey(const ValueKey('group-remove-mine-ask-yes')));
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(asked, hasLength(1));
    expect(asked.single, contains('"k":"$kGroupClearOwn"'));
  });

  testWidgets('declining the offer asks nobody', (tester) async {
    final (_, _, _, asked) = await erasable(tester);
    await tester.tap(find.byKey(const ValueKey('group-owner-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-remove-mine')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-remove-mine-confirm')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-remove-mine-ask-no')));
    await tester.pumpAndSettle();
    expect(asked, isEmpty);
  });

  testWidgets(
    '"erase for everyone" asks everyone and erases every author here',
    (tester) async {
      final (memberSvc, _, groupId, asked) = await erasable(tester);
      await tester.tap(find.byKey(const ValueKey('group-owner-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('group-erase-shared')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('group-erase-shared-confirm')),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));

      expect(asked, hasLength(1));
      expect(asked.single, contains('"k":"$kGroupClearAll"'));
      expect(
        await tester.runAsync(() => memberSvc.messagesOf(groupId)),
        isEmpty,
        reason: "the owner's message goes here too — this one is not only mine",
      );
    },
  );

  testWidgets(
    'the group\'s own answer to erase requests is set from the menu',
    (tester) async {
      final (memberSvc, _, groupId, _) = await erasable(tester);
      await tester.tap(find.byKey(const ValueKey('group-owner-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('group-clear-policy')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('group-clear-policy-admins')));
      await tester.pumpAndSettle();
      expect(
        await tester.runAsync(() => memberSvc.groupClearPolicy(groupId)),
        ClearRequestPolicy.admins,
      );
    },
  );
}
