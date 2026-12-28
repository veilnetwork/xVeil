import 'package:xveil/state/hosted_calls.dart';
import 'package:xveil/state/unified_inbox.dart';
import 'package:xveil/state/screen_lock_controller.dart';
import 'dart:async' show Completer;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:veil_media/veil_media.dart' show VeilVideoFrame;
import 'package:xveil/state/mac_media_permissions.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/crypto/blake3.dart';
import 'package:xveil/data/node/space_discovery_transport.dart';
import 'package:xveil/data/transport/veil_mailbox.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/domain/group_call.dart';
import 'package:xveil/domain/group_content.dart';
import 'package:xveil/domain/group_message.dart';
import 'package:xveil/domain/group_reaction.dart';
import 'package:xveil/domain/message_mention.dart';
import 'package:xveil/domain/space_abuse_report.dart';
import 'package:xveil/domain/space_discovery_carrier.dart';
import 'package:xveil/domain/space_post.dart';
import 'package:xveil/domain/video_publication.dart';
import 'package:xveil/domain/space_channel.dart';
import 'package:xveil/features/spaces/space_feed_screen.dart';
import 'package:xveil/features/spaces/space_list_screen.dart';
import 'package:xveil/features/spaces/space_moderation_screen.dart';
import 'package:xveil/features/spaces/space_post_comments_screen.dart';
import 'package:xveil/features/spaces/space_posts_screen.dart';
import 'package:xveil/features/spaces/space_screen.dart';
import 'package:xveil/features/spaces/public_space_posts_screen.dart';
import 'package:xveil/features/spaces/public_space_post_comments_screen.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/domain/space_moderation.dart';
import 'package:xveil/state/group_service_providers.dart';
import 'package:xveil/state/group_epoch_service.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/vnote_record_controller.dart';
import 'package:xveil/state/voice_record_controller.dart';

import 'support/fake_hv_container.dart';

NodeId _id(int value) =>
    NodeId(Uint8List.fromList(List<int>.filled(32, value)));

class _Signer implements GroupSigner {
  const _Signer(this.selfId);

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
  bool _valid(List<int> signature, List<int> publicKey) =>
      signature.length == 64 && publicKey.length == 32;
  @override
  bool verifyControl(ControlEntry value) =>
      _valid(value.signature, value.authorPubKey);
  @override
  bool verifyControlAt(ControlEntry value, int atUnixSecs) =>
      verifyControl(value);
  @override
  bool verifyMessage(GroupMessage value) =>
      _valid(value.signature, value.authorPubKey);
  @override
  bool verifyReaction(GroupReaction value) =>
      _valid(value.signature, value.authorPubKey);
  @override
  bool verifyPost(SpacePost value) =>
      _valid(value.signature, value.authorPubKey);
  @override
  bool verifyContentRequest(GroupContentRequest value) =>
      _valid(value.signature, value.authorPubKey);
  @override
  bool verifyCallSignal(GroupCallSignal value) =>
      _valid(value.signature, value.authorPubKey);
  @override
  bool verifyModerationAppeal(SpaceModerationAppeal value) =>
      _valid(value.signature, value.authorPubKey);
  @override
  bool verifyModerationAppealDecision(SpaceModerationAppealDecision value) =>
      _valid(value.signature, value.authorPubKey);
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
      _valid(signature, publicKey);
  @override
  bool verifySovereign({
    required String algorithm,
    required NodeId nodeId,
    required Uint8List publicKey,
    required Uint8List message,
    required Uint8List signature,
  }) => false;
}

class _DiscoverySigner extends _Signer {
  _DiscoverySigner._(this._publicKey, NodeId selfId) : super(selfId);

  factory _DiscoverySigner(int seed) {
    final publicKey = Uint8List.fromList(
      List<int>.generate(32, (index) => seed + index),
    );
    return _DiscoverySigner._(publicKey, NodeId(blake3Hash(publicKey)));
  }

  final Uint8List _publicKey;

  @override
  Uint8List get selfPubKey => Uint8List.fromList(_publicKey);

  @override
  bool verifyDetached({
    required NodeId signer,
    required Uint8List publicKey,
    required Uint8List message,
    required Uint8List signature,
  }) =>
      signer == NodeId(blake3Hash(publicKey)) &&
      signature.length == 64 &&
      publicKey.length == 32;
}

class _SpaceDiscoveryTransport implements SpaceDiscoveryTransport {
  final records = <Uint8List>[];

  @override
  Future<void> publish(Uint8List record) async {
    records.add(Uint8List.fromList(record));
  }

  @override
  Future<List<Uint8List>> resolve(
    SpaceDiscoveryCarrierRoute route, {
    Duration timeout = const Duration(seconds: 8),
  }) async => [
    for (final record in records)
      if (SpaceDiscoveryCarrier.fromBytes(record)?.route.sameAs(route) ?? false)
        Uint8List.fromList(record),
  ];
}

class _SpaceVoiceRecorder implements VoiceRecorder {
  bool disposed = false;

  @override
  int get elapsedMs => 1750;

  @override
  double get level => 0.6;

  @override
  bool start() => true;

  @override
  VoiceClip? stop({int waveformBars = 48}) => VoiceClip(
    bytes: Uint8List.fromList([1, 3, 5, 7]),
    durationMs: elapsedMs,
    waveform: List<double>.filled(waveformBars, 0.6),
  );

  @override
  void dispose() => disposed = true;
}

class _SpaceVnoteRecorder implements VnoteRecorder {
  bool disposed = false;

  @override
  int get elapsedMs => 2400;

  @override
  double get level => 0.4;

  @override
  VeilVideoFrame? frame() => null;

  @override
  Future<bool> start() async => true;

  @override
  VnoteClip? stop() =>
      VnoteClip(bytes: Uint8List.fromList([2, 4, 6, 8]), durationMs: elapsedMs);

  @override
  void dispose() => disposed = true;
}

Widget _host(
  GroupService service,
  Widget child, {
  Storage? storage,
  VoiceRecorderFactory? voiceRecorderFactory,
  VnoteRecorderFactory? vnoteRecorderFactory,
}) => ProviderScope(
  overrides: [
    groupServiceProvider.overrideWithValue(service),
    if (storage != null) storageProvider.overrideWithValue(storage),
    if (voiceRecorderFactory != null)
      voiceRecorderFactoryProvider.overrideWithValue(voiceRecorderFactory),
    if (vnoteRecorderFactory != null)
      vnoteRecorderFactoryProvider.overrideWithValue(vnoteRecorderFactory),
    if (voiceRecorderFactory != null || vnoteRecorderFactory != null)
      micPermissionProvider.overrideWithValue(
          () async => MediaPermissionStatus.allowed,
        ),
    if (vnoteRecorderFactory != null)
      cameraPermissionProvider.overrideWithValue(
          () async => MediaPermissionStatus.allowed,
        ),
  ],
  child: MaterialApp(
    localizationsDelegates: AppL10n.localizationsDelegates,
    supportedLocales: AppL10n.supportedLocales,
    home: child,
  ),
);

Widget _routerHost(GroupService service, GoRouter router, {Storage? storage}) =>
    ProviderScope(
      overrides: [
        groupServiceProvider.overrideWithValue(service),
        if (storage != null) storageProvider.overrideWithValue(storage),
      ],
      child: MaterialApp.router(
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        routerConfig: router,
      ),
    );

class _ScheduleReadFixture extends GroupService {
  _ScheduleReadFixture(super.storage, super.signer);

  bool refuseReads = false;

  @override
  Future<List<ScheduledSpacePost>> scheduledSpacePosts(NodeId spaceId) async {
    if (refuseReads) throw StateError('scheduled list temporarily unavailable');
    return super.scheduledSpacePosts(spaceId);
  }
}

class _Unlocked extends ScreenLockController {
  @override
  ScreenLockState build() => const ScreenLockState();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'All combines real feeds, collapses a shared post and filters by owner',
    (tester) async {
      Future<GroupService> create(int n, String name) async {
        final storage = FakeHvContainer().storage();
        await storage.open(password: 'pw', createIfMissing: true);
        final service = GroupService(storage, _Signer(_id(n)));
        final space = await service.createSpace(
          name,
          visibility: SpaceVisibility.public,
        );
        await service.publishSpacePost(
          space,
          title: name,
          body: 'body $n',
          broadcast: false,
        );
        return service;
      }

      final first = await create(1, 'First');
      final second = await create(2, 'Second');
      HostedIdentity hosted(String label, GroupService service) =>
          HostedIdentity(
            label,
            service.selfId,
            ProviderContainer(
              overrides: [groupServiceProvider.overrideWithValue(service)],
            ),
          );
      final work = hosted('work', second);
      final shared = hosted('shared', first);
      addTearDown(work.dispose);
      addTearDown(shared.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            groupServiceProvider.overrideWithValue(first),
            activeIdentityProvider.overrideWith((_) => 'home'),
            screenLockProvider.overrideWith(() => _Unlocked()),
            unifiedInboxIdentitiesProvider.overrideWithValue([
              'home',
              'work',
              'shared',
            ]),
            hostedIdentitiesProvider.overrideWithValue([work, shared]),
          ],
          child: const MaterialApp(
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: SpaceFeedScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('body 1'), findsOneWidget);
      expect(find.text('body 2'), findsOneWidget);
      expect(find.byType(DropdownButton<String>), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('feed-picker')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<(String, String?)>(('feed-filter', 'work'))),
      );
      await tester.pumpAndSettle();
      expect(find.text('body 1'), findsNothing);
      expect(find.text('body 2'), findsOneWidget);
      expect(
        ProviderScope.containerOf(
          tester.element(find.byType(SpaceFeedScreen)),
        ).read(activeIdentityProvider),
        'home',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    },
  );

  testWidgets('Feed renders a separate chronological Space publication', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final service = GroupService(storage, _Signer(_id(1)));
    final spaceId = await service.createSpace(
      'Protocol lab',
      visibility: SpaceVisibility.public,
    );
    final post = await service.publishSpacePost(
      spaceId,
      title: 'Release',
      body: 'A post, not a channel message',
      broadcast: false,
    );
    expect(
      await service.setSpacePostPinned(spaceId, post!.postId, true),
      isTrue,
    );

    await tester.pumpWidget(_host(service, const SpaceFeedScreen()));
    await tester.pumpAndSettle();
    final l = AppL10n.of(tester.element(find.byType(SpaceFeedScreen)));
    expect(find.text(l.feedPinnedTitle), findsNWidgets(2));
    expect(find.text('Protocol lab'), findsOneWidget);
    expect(
      find.text('Release'),
      findsOneWidget,
      reason: 'pin must not duplicate',
    );
    expect(find.text('A post, not a channel message'), findsOneWidget);
    await tester.tap(
      find.byKey(ValueKey('space-post-add-reaction-${post.postId}')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('👍'));
    await tester.pumpAndSettle();
    expect(find.text('👍 1'), findsOneWidget);
    expect((await service.spacePostReactionsOf(spaceId))[post.postId]?['👍'], [
      _id(1),
    ]);
    await tester.tap(
      find.byKey(ValueKey('space-feed-post-menu-${post.postId}')),
    );
    await tester.pumpAndSettle();
    expect(find.text(l.spacePostUnpin), findsOneWidget);
    expect(find.text(l.spacePostDelete), findsOneWidget);
    await tester.tap(find.text(l.feedPostHide));
    await tester.pumpAndSettle();
    expect(find.text('Release'), findsNothing);
    expect(find.text(l.feedPostHidden), findsOneWidget);
    expect(await service.postsOf(spaceId), hasLength(1));

    await tester.tap(find.text(l.feedPostUndo));
    await tester.pumpAndSettle();
    expect(find.text('Release'), findsOneWidget);

    await tester.tap(
      find.byKey(ValueKey('space-feed-post-menu-${post.postId}')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.spacePostDelete));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('space-post-delete-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('Release'), findsNothing);
    expect(await service.postsOf(spaceId), isEmpty);
  });

  testWidgets(
    'Feed exposes exact moderation and pin actions only to authorized members',
    (tester) async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final owner = _id(11);
      final author = _id(12);
      final reader = _id(13);
      final ownerService = GroupService(storage, _Signer(owner));
      final authorService = GroupService(storage, _Signer(author));
      final readerService = GroupService(storage, _Signer(reader));
      final spaceId = await ownerService.createSpace(
        'Moderated feed',
        visibility: SpaceVisibility.public,
      );
      for (final member in [author, reader]) {
        expect(
          await ownerService.addControlOp(
            spaceId,
            ControlOp.addMember,
            target: member,
            role: GroupRole.member,
          ),
          isTrue,
        );
      }
      final post = await authorService.publishSpacePost(
        spaceId,
        title: 'Review target',
        body: 'Visible to every member',
        broadcast: false,
      );
      expect(post, isNotNull);

      await tester.pumpWidget(_host(readerService, const SpaceFeedScreen()));
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(SpaceFeedScreen)));
      await tester.tap(
        find.byKey(ValueKey('space-feed-post-menu-${post!.postId}')),
      );
      await tester.pumpAndSettle();
      expect(find.text(l.spacePostPin), findsNothing);
      expect(find.text(l.spacePostDelete), findsNothing);
      expect(find.text(l.spaceModerationDeletePost), findsNothing);
      expect(find.text(l.feedPostHide), findsOneWidget);
      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();

      await tester.pumpWidget(_host(ownerService, const SpaceFeedScreen()));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('space-feed-post-menu-${post.postId}')),
      );
      await tester.pumpAndSettle();
      expect(find.text(l.spacePostPin), findsOneWidget);
      expect(find.text(l.spaceModerationDeletePost), findsOneWidget);
      expect(find.text(l.spacePostDelete), findsNothing);
      await tester.tap(find.text(l.spaceModerationDeletePost));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('space-post-moderation-reason')),
        'Feed cleanup',
      );
      await tester.tap(
        find.byKey(const ValueKey('space-post-moderation-confirm')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Review target'), findsNothing);
      expect(await ownerService.postsOf(spaceId), isEmpty);
      final audit = await ownerService.spaceModerationAudit(spaceId);
      expect(audit.single.action.kind, SpaceModerationKind.deletePost);
      expect(audit.single.action.reason, 'Feed cleanup');
    },
  );

  testWidgets('Feed filters publication types and persists the selection', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final signer = _Signer(_id(7));
    final service = GroupService(storage, signer);
    final spaceId = await service.createSpace(
      'Media lab',
      visibility: SpaceVisibility.public,
    );
    await service.publishSpacePost(
      spaceId,
      title: 'Plain update',
      body: '',
      broadcast: false,
    );
    await service.publishSpacePost(
      spaceId,
      title: 'Long read',
      body: '',
      type: SpacePostType.article,
      broadcast: false,
    );

    await tester.pumpWidget(_host(service, const SpaceFeedScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Plain update'), findsOneWidget);
    expect(find.text('Long read'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('space-feed-type-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('space-feed-filter-post')));
    await tester.tap(find.byKey(const ValueKey('space-feed-filter-apply')));
    await tester.pumpAndSettle();
    expect(find.text('Plain update'), findsNothing);
    expect(find.text('Long read'), findsOneWidget);
    expect(
      await service.spaceFeedTypeFilter(),
      SpacePostType.values.where((type) => type != SpacePostType.post).toSet(),
    );

    final reopened = GroupService(storage, signer);
    await tester.pumpWidget(_host(reopened, const SpaceFeedScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Plain update'), findsNothing);
    expect(find.text('Long read'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('space-feed-type-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('space-feed-filter-all')));
    await tester.tap(find.byKey(const ValueKey('space-feed-filter-apply')));
    await tester.pumpAndSettle();
    expect(find.text('Plain update'), findsOneWidget);
    expect(find.text('Long read'), findsOneWidget);
  });

  testWidgets(
    'Feed exposes community mentions and combines mention/time/space filters',
    (tester) async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final owner = _id(31);
      final member = _id(32);
      final ownerService = GroupService(storage, _Signer(owner));
      final spaceId = await ownerService.createSpace(
        'Mentioned community',
        visibility: SpaceVisibility.public,
      );
      expect(
        await ownerService.addControlOp(
          spaceId,
          ControlOp.addMember,
          target: member,
          role: GroupRole.member,
        ),
        isTrue,
      );
      await ownerService.publishSpacePost(
        spaceId,
        title: 'Ordinary',
        body: 'No target here',
        broadcast: false,
      );
      await ownerService.publishSpacePost(
        spaceId,
        title: 'For you',
        body: 'Hello ${encodeMessageMention(member)}',
        broadcast: false,
      );
      final memberService = GroupService(storage, _Signer(member));

      await tester.pumpWidget(_host(memberService, const SpaceFeedScreen()));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('space-feed-mentions-open')),
        findsOneWidget,
      );
      expect(find.text('Ordinary'), findsOneWidget);
      expect(find.text('For you'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('space-feed-type-filter')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('space-feed-filter-time-lastHour')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('space-feed-filter-community-${spaceId.hex}')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('space-feed-filter-mentions')),
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('space-feed-filter-apply')),
      );
      await tester.tap(find.byKey(const ValueKey('space-feed-filter-apply')));
      await tester.pumpAndSettle();

      expect(find.text('Ordinary'), findsNothing);
      expect(find.text('For you'), findsOneWidget);
      expect((await memberService.spaceFeedFilter()).mentionsOnly, isTrue);
    },
  );

  testWidgets(
    'public-only Feed and exact post route stay read-only with a back path',
    (tester) async {
      final ownerStorage = FakeHvContainer().storage();
      final readerStorage = FakeHvContainer().storage();
      await ownerStorage.open(password: 'owner', createIfMissing: true);
      await readerStorage.open(password: 'reader', createIfMissing: true);
      final owner = _id(41);
      final reader = _id(42);
      late final GroupService readerService;
      final ownerService = GroupService(
        ownerStorage,
        _Signer(owner),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sendPublicFeedChunk: (requester, chunkJson) async {
          expect(requester, reader);
          readerService.handlePublicFeedObjectChunk(owner, chunkJson);
        },
      );
      readerService = GroupService(
        readerStorage,
        _Signer(reader),
        sendPublicFeedRequest: (holder, requestJson) async {
          expect(holder, owner);
          await ownerService.handlePublicFeedObjectRequest(reader, requestJson);
        },
      );
      addTearDown(ownerService.dispose);
      addTearDown(readerService.dispose);
      final spaceId = await ownerService.createSpace(
        'Verified public reader',
        visibility: SpaceVisibility.public,
        discoverable: true,
      );
      final post = await ownerService.publishSpacePost(
        spaceId,
        title: 'Exact public mention',
        body: 'Hello ${encodeMessageMention(reader)}',
        broadcast: false,
      );
      expect(
        await ownerService.commentOnSpacePost(
          spaceId,
          post!.postId,
          'Explicitly public answer',
          publiclyVisible: true,
          broadcast: false,
        ),
        isTrue,
      );
      expect(
        await ownerService.reactToSpacePost(
          spaceId,
          post.postId,
          '👍',
          publiclyVisible: true,
          broadcast: false,
        ),
        isTrue,
      );
      final publication = await ownerService
          .buildSpacePublicDiscoveryPublication(spaceId);
      expect(publication, isNotNull);
      expect(
        await readerService.subscribeToPublicSpace(
          publication!.discovery.descriptor,
          [publication.discovery.holder],
        ),
        isNotNull,
      );

      await tester.pumpWidget(
        _host(readerService, const SpaceFeedScreen(), storage: readerStorage),
      );
      await tester.pumpAndSettle();
      expect(find.text('Exact public mention'), findsOneWidget);
      expect(
        find.byKey(ValueKey('space-post-add-reaction-${post.postId}')),
        findsNothing,
      );
      expect(
        find.byKey(ValueKey('space-feed-comments-${post.postId}')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('space-post-reaction-${post.postId}-👍')),
        findsOneWidget,
      );

      late final GoRouter router;
      router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(path: '/', builder: (_, _) => const SpaceListScreen()),
          GoRoute(
            path: '/space/:id/public-posts',
            builder: (_, state) => PublicSpacePostsScreen(
              spaceIdHex: state.pathParameters['id']!,
              initialPostId: state.uri.queryParameters['post'],
            ),
          ),
          GoRoute(
            path: '/space/:id/public-comments',
            builder: (_, state) => PublicSpacePostCommentsScreen(
              spaceIdHex: state.pathParameters['id']!,
              postId: state.uri.queryParameters['post'] ?? '',
              initialCommentRef: state.uri.queryParameters['comment'],
            ),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        _routerHost(readerService, router, storage: readerStorage),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SpaceListScreen), findsOneWidget);
      expect(
        find.byKey(ValueKey('public-space-subscription-${spaceId.hex}')),
        findsOneWidget,
      );
      expect(find.text('Verified public reader'), findsOneWidget);

      await tester.tap(
        find.byKey(ValueKey('public-space-subscription-${spaceId.hex}')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(PublicSpacePostsScreen), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.byType(SpaceListScreen), findsOneWidget);

      router.push(
        '/space/${spaceId.hex}/public-posts?post=${Uri.encodeQueryComponent(post.postId)}',
      );
      await tester.pumpAndSettle();

      expect(find.byType(PublicSpacePostsScreen), findsOneWidget);
      expect(find.byType(BackButton), findsOneWidget);
      expect(find.text('Verified public reader'), findsOneWidget);
      expect(find.text('Exact public mention'), findsOneWidget);
      expect(
        find.byKey(ValueKey('public-space-post-${post.postId}')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('public-space-feed-toggle')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('public-space-notifications-toggle')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('public-space-join')), findsOneWidget);
      expect(find.byIcon(Icons.edit_outlined), findsNothing);
      expect(
        find.byKey(ValueKey('public-space-comments-${post.postId}')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(ValueKey('public-space-comments-${post.postId}')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(PublicSpacePostCommentsScreen), findsOneWidget);
      expect(find.text('Explicitly public answer'), findsOneWidget);
      expect(
        find.byKey(ValueKey('space-post-reaction-${post.postId}-👍')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('space-post-add-reaction-${post.postId}')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey('public-space-comments-back')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(PublicSpacePostsScreen), findsOneWidget);
    },
  );

  testWidgets(
    'Communities discovery resolves an exact node id and subscribes safely',
    (tester) async {
      final ownerStorage = FakeHvContainer().storage();
      final readerStorage = FakeHvContainer().storage();
      await ownerStorage.open(password: 'owner', createIfMissing: true);
      await readerStorage.open(password: 'reader', createIfMissing: true);
      final ownerSigner = _DiscoverySigner(51);
      final readerSigner = _DiscoverySigner(52);
      final owner = ownerSigner.selfId;
      final reader = readerSigner.selfId;
      final discoveryTransport = _SpaceDiscoveryTransport();
      late final GroupService readerService;
      final ownerService = GroupService(
        ownerStorage,
        ownerSigner,
        spaceDiscoveryTransport: discoveryTransport,
        sendPublicFeedChunk: (requester, chunkJson) async {
          expect(requester, reader);
          readerService.handlePublicFeedObjectChunk(owner, chunkJson);
        },
      );
      readerService = GroupService(
        readerStorage,
        readerSigner,
        spaceDiscoveryTransport: discoveryTransport,
        sendPublicFeedRequest: (holder, requestJson) async {
          expect(holder, owner);
          await ownerService.handlePublicFeedObjectRequest(reader, requestJson);
        },
      );
      addTearDown(ownerService.dispose);
      addTearDown(readerService.dispose);

      final spaceId = await ownerService.createSpace(
        'Exact discovery garden',
        description: 'Owner-signed allowlist profile',
        visibility: SpaceVisibility.public,
        discoverable: true,
      );
      final channelId = await ownerService.createChannel(
        spaceId,
        name: 'Evening bulletin',
        kind: SpaceChannelKind.text,
      );
      final channel = (await ownerService.channelsOf(
        spaceId,
      )).singleWhere((c) => c.channelId == channelId);
      expect(await ownerService.setChannelSearchListing(channel, true), isTrue);
      await ownerService.publishSpacePost(
        spaceId,
        title: 'Verified history',
        body: 'No membership material',
        broadcast: false,
      );
      expect((await ownerService.publishPublicSpaceDiscovery()).complete, true);

      late final GoRouter router;
      router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(path: '/', builder: (_, _) => const SpaceListScreen()),
          GoRoute(
            path: '/space/:id/public-posts',
            builder: (_, state) => PublicSpacePostsScreen(
              spaceIdHex: state.pathParameters['id']!,
              initialPostId: state.uri.queryParameters['post'],
            ),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        _routerHost(readerService, router, storage: readerStorage),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('space-public-discovery-action')),
      );
      await tester.pumpAndSettle();
      final semantics = tester.ensureSemantics();
      final queryField = tester.widget<TextField>(
        find.byKey(const ValueKey('public-space-discovery-query')),
      );
      expect(queryField.autocorrect, isFalse);
      expect(queryField.enableSuggestions, isFalse);
      expect(queryField.decoration?.labelText, 'Search');
      expect(
        find.bySemanticsLabel(
          'Enter at least two characters of a community or channel name, or the exact community node_id.',
        ),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey('public-space-discovery-query')),
        'Exact discovery',
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.text('Exact discovery garden'), findsOneWidget);
      expect(find.textContaining('One source.'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('public-space-discovery-query')),
        'bulletin',
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.text('Exact discovery garden'), findsOneWidget);
      expect(find.textContaining('Evening bulletin'), findsOneWidget);
      expect(await readerService.load(spaceId), isNull);

      await tester.enterText(
        find.byKey(const ValueKey('public-space-discovery-query')),
        spaceId.hex,
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      expect(find.text('Exact discovery garden'), findsOneWidget);
      expect(
        find.textContaining('Owner-signed allowlist profile'),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('public-space-discovery-result-${spaceId.hex}')),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('1 verified community'), findsOneWidget);
      expect(find.textContaining('1 verified source'), findsOneWidget);
      await expectLater(
        tester,
        meetsGuideline(labeledTapTargetGuideline),
      );
      await expectLater(
        tester,
        meetsGuideline(textContrastGuideline),
      );

      await tester.tap(
        find.byKey(ValueKey('public-space-discovery-subscribe-${spaceId.hex}')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(PublicSpacePostsScreen), findsOneWidget);
      expect(find.text('Verified history'), findsOneWidget);
      expect(await readerService.load(spaceId), isNull);
      expect(await readerService.stateOf(spaceId), isNull);

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.byType(SpaceListScreen), findsOneWidget);
      expect(
        find.byKey(ValueKey('public-space-subscription-${spaceId.hex}')),
        findsOneWidget,
      );
      semantics.dispose();
    },
  );

  testWidgets('Feed drops its rendered snapshot immediately after leaving', (
    tester,
  ) async {
    final ownerStorage = FakeHvContainer().storage();
    await ownerStorage.open(password: 'pw', createIfMissing: true);
    final ownerService = GroupService(ownerStorage, _Signer(_id(1)));
    final bob = _id(2);
    final spaceId = await ownerService.createSpace(
      'Private timeline',
      visibility: SpaceVisibility.public,
    );
    expect(
      await ownerService.addControlOp(
        spaceId,
        ControlOp.addMember,
        target: bob,
        role: GroupRole.member,
      ),
      isTrue,
    );
    expect(
      await ownerService.publishSpacePost(
        spaceId,
        title: 'Must disappear now',
        body: 'No stale frame after leave',
        broadcast: false,
      ),
      isNotNull,
    );

    final bobStorage = FakeHvContainer().storage();
    await bobStorage.open(password: 'pw', createIfMissing: true);
    final bobService = GroupService(bobStorage, _Signer(bob));
    expect(
      await bobService.ingestSnapshot(
        ownerService.snapshotJson(
          (await ownerService.load(spaceId))!,
          recipient: bob,
        ),
      ),
      isTrue,
    );
    await tester.pumpWidget(_host(bobService, const SpaceFeedScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Must disappear now'), findsOneWidget);

    expect(await bobService.leaveGroup(spaceId), isTrue);
    await tester.pump();
    expect(
      find.text('Must disappear now'),
      findsNothing,
      reason: 'the old snapshot must be discarded before async reload ends',
    );
    await tester.pumpAndSettle();
    expect(await bobService.spaceFeed(), isEmpty);
  });

  for (final editing in [false, true]) {
    testWidgets(
      'a failed Space publication retains the editor editing=$editing',
      (tester) async {
        final storage = FaultedGroupPublicationStorage();
        await storage.open(password: 'pw', createIfMissing: true);
        final service = GroupService(storage, _Signer(_id(2)));
        final spaceId = await service.createSpace(
          'Writers',
          visibility: SpaceVisibility.public,
        );
        final original = editing
            ? await service.publishSpacePost(spaceId, body: 'Original post')
            : null;
        final held = Completer<void>();
        try {
          await tester.pumpWidget(
            _host(
              service,
              SpacePostsScreen(spaceIdHex: spaceId.hex),
              storage: storage,
            ),
          );
          await tester.pumpAndSettle();
          final l = AppL10n.of(tester.element(find.byType(SpacePostsScreen)));
          if (original != null) {
            await tester.tap(
              find.byKey(ValueKey('space-post-menu-${original.postId}')),
            );
            await tester.pumpAndSettle();
            await tester.tap(find.text(l.spacePostEdit));
          } else {
            await tester.tap(find.byIcon(Icons.edit_outlined));
          }
          await tester.pumpAndSettle();

          final body = find.byKey(const ValueKey('space-post-body-field'));
          final submit = find.byKey(
            ValueKey(editing ? 'space-post-save-edit' : 'space-post-publish'),
          );
          await tester.enterText(body, 'Keep these changes');
          await tester.pump();
          storage.beforePublication = () async {
            await held.future;
            throw StateError('write refused');
          };
          await tester.tap(submit);
          await tester.pump();
          expect(tester.widget<TextField>(body).readOnly, isTrue);
          expect(tester.widget<FilledButton>(submit).onPressed, isNull);
          held.complete();
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(
            tester.widget<TextField>(body).controller?.text,
            'Keep these changes',
          );
          expect(tester.widget<FilledButton>(submit).onPressed, isNotNull);
          expect(find.text(l.spacePostSubmitFailed), findsOneWidget);
          expect(
            (await service.load(spaceId))!.posts,
            hasLength(editing ? 1 : 0),
          );

          storage.beforePublication = null;
          storage.losePublicationReply = true;
          await tester.tap(submit);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(body, findsNothing);
          expect(
            (await service.postsOf(spaceId)).single.body,
            'Keep these changes',
          );
          expect(
            (await service.load(spaceId))!.posts,
            hasLength(editing ? 2 : 1),
          );
          expect(await service.spacePostDraft(spaceId), isNull);
        } finally {
          if (!held.isCompleted) held.complete();
          await tester.pumpWidget(const SizedBox.shrink());
          await service.dispose();
          await storage.close();
        }
      },
    );
  }

  testWidgets('reopening a publication editor skips a consumed local draft', (
    tester,
  ) async {
    final storage = FaultedGroupPublicationStorage();
    await storage.open(password: 'pw', createIfMissing: true);
    final service = GroupService(storage, _Signer(_id(2)));
    final spaceId = await service.createSpace(
      'Publication recovery',
      visibility: SpaceVisibility.public,
    );
    storage.refuseDraftRemoval = true;
    try {
      await tester.pumpWidget(
        _host(
          service,
          SpacePostsScreen(spaceIdHex: spaceId.hex),
          storage: storage,
        ),
      );
      await tester.pumpAndSettle();
      final composer = find.byIcon(Icons.edit_outlined);
      final body = find.byKey(const ValueKey('space-post-body-field'));
      final publish = find.byKey(const ValueKey('space-post-publish'));
      const text = 'Deliberately repeated text';
      await tester.tap(composer);
      await tester.pumpAndSettle();
      await tester.enterText(body, text);
      await tester.pump();
      await tester.tap(publish);
      await tester.pumpAndSettle();
      expect((await service.postsOf(spaceId)).single.body, text);
      expect(
        await storage.loadFile('space.post-draft.v1:${spaceId.hex}'),
        isNotNull,
      );

      await tester.tap(composer);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(body).controller?.text, isEmpty);
      await tester.enterText(body, text);
      await tester.pump();
      storage.refuseDraftRemoval = false;
      await tester.tap(publish);
      await tester.pumpAndSettle();
      expect((await service.postsOf(spaceId)).map((post) => post.body), [
        text,
        text,
      ]);
      expect(await service.spacePostDraft(spaceId), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await service.dispose();
      await storage.close();
    }
  });

  testWidgets(
    'Video studio publishes a single video with signed creator metadata',
    (tester) async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final service = GroupService(storage, _Signer(_id(2)));
      final spaceId = await service.createSpace(
        'Studio',
        visibility: SpaceVisibility.public,
      );
      final video = MediaObject(
        kind: 'video',
        cid: '1' * 64,
        name: 'film.mp4',
        mimeType: 'video/mp4',
        size: 500,
      );
      final cover = MediaObject(
        kind: videoCoverKind,
        cid: '2' * 64,
        name: 'cover.png',
        mimeType: 'image/png',
        size: 100,
        width: 64,
        height: 64,
      );
      final caption = MediaObject(
        kind: videoSubtitleKind,
        cid: '3' * 64,
        name: 'ru.srt',
        mimeType: 'application/x-subrip',
        size: 50,
      );
      try {
        await tester.pumpWidget(
          _host(
            service,
            SpacePostsScreen(
              spaceIdHex: spaceId.hex,
              videoCreatorMode: true,
              mediaPicker: (_) async => (media: [video], rejected: 0),
              videoSupplementPicker: (kind) async =>
                  kind == VideoPublicationSupplement.cover ? cover : caption,
            ),
            storage: storage,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.video_call_outlined));
        await tester.pumpAndSettle();
        final l = AppL10n.of(tester.element(find.byType(SpacePostsScreen)));
        await tester.enterText(
          find.byKey(const ValueKey('space-post-title-field')),
          'Film',
        );
        await tester.enterText(
          find.byKey(const ValueKey('space-post-body-field')),
          'Description',
        );
        await tester.pumpAndSettle();
        Future<void> tapVisible(Finder f) async {
          await tester.ensureVisible(f);
          await tester.pumpAndSettle();
          await tester.tap(f);
          await tester.pumpAndSettle();
        }

        await tapVisible(find.byKey(const ValueKey('space-post-attach-media')));
        await tapVisible(find.byKey(const ValueKey('space-video-advanced')));
        await tapVisible(find.text(l.mediaAddCover));
        await tapVisible(find.text(l.mediaAddSubtitleTrack));
        await tapVisible(find.text(l.mediaVideoTags));
        await tester.enterText(find.byType(TextFormField).last, 'Кино, test');
        await tester.tap(find.text(l.actionSave).last);
        await tester.pumpAndSettle();
        await tapVisible(find.byKey(const ValueKey('space-post-publish')));
        final post = (await service.postsOf(spaceId)).single;
        expect(post.title, 'Film');
        final details = VideoPublicationDetails.fromPost(post)!;
        expect(details.description, 'Description');
        expect(details.tags, ['Кино', 'test']);
        expect(details.video.cid, video.cid);
        expect(details.cover!.cid, cover.cid);
        expect(details.subtitles.single.cid, caption.cid);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await service.dispose();
        await storage.close();
      }
    },
  );

  testWidgets('Space publications screen composes and publishes through ACL', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final service = GroupService(storage, _Signer(_id(2)));
    final spaceId = await service.createSpace(
      'Writers',
      visibility: SpaceVisibility.public,
    );

    await tester.pumpWidget(
      _host(service, SpacePostsScreen(spaceIdHex: spaceId.hex)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();
    final l = AppL10n.of(tester.element(find.byType(SpacePostsScreen)));
    expect(find.text(l.spacePostCreateTitle), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('space-post-type-field')));
    await tester.pumpAndSettle();
    expect(find.text(l.spacePostTypePost), findsWidgets);
    expect(find.text(l.spacePostTypeArticle), findsOneWidget);
    expect(find.text(l.spacePostTypeVideo), findsOneWidget);
    expect(find.text(l.spacePostTypeShortVideo), findsOneWidget);
    expect(find.text(l.spacePostTypeAudio), findsOneWidget);
    expect(find.text(l.spacePostTypeVoiceMessage), findsOneWidget);
    await tester.tap(find.text(l.spacePostTypeShortVideo));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('space-post-body-field')),
      'Fresh update',
    );
    await tester.pump();
    await tester.tap(find.text(l.actionCancel));
    await tester.pumpAndSettle();
    final savedDraft = await service.spacePostDraft(spaceId);
    expect(savedDraft?.body, 'Fresh update');
    expect(savedDraft?.type, SpacePostType.shortVideo);
    expect((await service.load(spaceId))!.posts, isEmpty);

    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();
    final restoredBody = tester.widget<TextField>(
      find.byKey(const ValueKey('space-post-body-field')),
    );
    expect(restoredBody.controller?.text, 'Fresh update');
    expect(
      tester
          .widget<DropdownButtonFormField<SpacePostType>>(
            find.byKey(const ValueKey('space-post-type-field')),
          )
          .initialValue,
      SpacePostType.shortVideo,
    );
    await tester.tap(find.byKey(const ValueKey('space-post-publish')));
    await tester.pumpAndSettle();
    expect(find.text('Fresh update'), findsOneWidget);
    expect((await service.load(spaceId))!.messages, isEmpty);
    expect((await service.load(spaceId))!.posts, hasLength(1));
    expect(
      (await service.postsOf(spaceId)).single.type,
      SpacePostType.shortVideo,
    );
    expect(await service.spacePostDraft(spaceId), isNull);

    final postId = (await service.postsOf(spaceId)).single.postId;
    final menu = find.byKey(ValueKey('space-post-menu-$postId'));
    await tester.ensureVisible(menu);
    await tester.pumpAndSettle();
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.spacePostEdit));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('space-post-body-field')),
      'Corrected update',
    );
    await tester.tap(find.byKey(const ValueKey('space-post-save-edit')));
    await tester.pumpAndSettle();
    expect(find.text('Corrected update'), findsOneWidget);
    expect(find.text(l.spacePostEdited), findsOneWidget);
    expect((await service.load(spaceId))!.posts, hasLength(2));

    await tester.ensureVisible(menu);
    await tester.pumpAndSettle();
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.spacePostPin));
    await tester.pumpAndSettle();
    expect(find.text(l.spacePostPinned), findsOneWidget);
    expect((await service.postsOf(spaceId)).single.pinned, isTrue);

    await tester.ensureVisible(menu);
    await tester.pumpAndSettle();
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.spacePostDelete));
    await tester.pumpAndSettle();
    expect(find.text(l.spacePostDeleteTitle), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('space-post-delete-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('Corrected update'), findsNothing);
    expect(await service.postsOf(spaceId), isEmpty);
    expect((await service.load(spaceId))!.posts, hasLength(3));
  });

  testWidgets(
    'a refused discussion write keeps the comment and permits retry',
    (tester) async {
      final storage = FaultedGroupPublicationStorage();
      await storage.open(password: 'pw', createIfMissing: true);
      final self = _id(8);
      final service = GroupService(
        storage,
        _Signer(self),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: self),
        ),
      );
      final spaceId = await service.createSpace('Discussion fault test');
      final post = (await service.publishSpacePost(
        spaceId,
        title: 'Review',
        body: 'Test the discussion composer.',
        broadcast: false,
      ))!;
      final media = MediaObject(
        contentId: 'f' * 64,
        kind: 'image',
        name: 'draft.png',
        mimeType: 'image/png',
        size: 64,
      );
      const fieldKey = ValueKey('space-post-comment-composer');
      const sendKey = ValueKey('space-post-comment-send');
      final held = Completer<void>();
      var attempts = 0;
      try {
        await tester.pumpWidget(
          _host(
            service,
            SpacePostCommentsScreen(
              spaceIdHex: spaceId.hex,
              postId: post.postId,
              mediaPicker: (_) async => (media: [media], rejected: 0),
            ),
            storage: storage,
          ),
        );
        await tester.pumpAndSettle();
        final field = find.byKey(fieldKey);
        final send = find.byKey(sendKey);
        await tester.enterText(field, 'keep this comment');
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('space-post-comment-attach')),
        );
        await tester.pumpAndSettle();
        storage.beforePublication = () async {
          attempts++;
          await held.future;
          throw StateError('discussion write refused');
        };
        await tester.tap(send);
        await tester.pump();
        expect(tester.widget<TextField>(field).readOnly, isTrue);
        held.complete();
        await tester.pump();
        expect(tester.takeException(), isNull);
        await tester.pumpAndSettle();

        expect(attempts, 1);
        expect(
          await service.spacePostCommentsOf(spaceId, post.postId),
          isEmpty,
        );
        expect(
          tester.widget<TextField>(field).controller?.text,
          'keep this comment',
        );
        expect(find.text('draft.png'), findsOneWidget);
        expect(tester.widget<IconButton>(send).onPressed, isNotNull);
        storage.beforePublication = null;
        await tester.tap(send);
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(field).controller?.text, isEmpty);
        final committed = (await service.spacePostCommentsOf(
          spaceId,
          post.postId,
        )).single;
        expect(committed.body, 'keep this comment');
        expect(committed.attachment?.cid, media.cid);
      } finally {
        if (!held.isCompleted) held.complete();
        await tester.pumpWidget(const SizedBox.shrink());
        await service.dispose();
        await storage.close();
      }
    },
  );

  testWidgets(
    'Space publication discussion sends replies without becoming channel history',
    (tester) async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final service = GroupService(
        storage,
        _Signer(_id(8)),
        epochService: GroupEpochService(
          LoopbackMailboxCrypto(senderForOpen: _id(8)),
        ),
      );
      final spaceId = await service.createSpace(
        'Discussion UI',
        visibility: SpaceVisibility.public,
      );
      final post = (await service.publishSpacePost(
        spaceId,
        title: 'Design review',
        body: 'Discuss this independently from channels.',
        broadcast: false,
      ))!;
      final commentMedia = MediaObject(
        contentId: 'f' * 64,
        kind: 'image',
        name: 'diagram.png',
        mimeType: 'image/png',
        size: 64,
      );

      await tester.pumpWidget(
        _host(
          service,
          SpacePostCommentsScreen(
            spaceIdHex: spaceId.hex,
            postId: post.postId,
            mediaPicker: (_) async => (media: [commentMedia], rejected: 0),
          ),
          storage: storage,
        ),
      );
      await tester.pumpAndSettle();
      final l = AppL10n.of(
        tester.element(find.byType(SpacePostCommentsScreen)),
      );
      expect(find.text('Design review'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('space-post-comments-back')),
        findsOneWidget,
      );
      expect(find.text(l.spacePostCommentsEmpty), findsOneWidget);
      expect(
        find.byKey(const ValueKey('space-post-comment-public')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey('space-post-comment-send')),
            )
            .onPressed,
        isNull,
      );

      await tester.enterText(
        find.byKey(const ValueKey('space-post-comment-composer')),
        'First comment',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('space-post-comment-public')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('space-post-comment-send')));
      await tester.pumpAndSettle();
      expect(find.text('First comment'), findsOneWidget);

      final original = (await service.spacePostCommentsOf(
        spaceId,
        post.postId,
      )).single;
      await tester.enterText(
        find.byKey(const ValueKey('space-post-comment-composer')),
        'Preserved draft',
      );
      await tester.tap(
        find.byKey(ValueKey('space-post-comment-edit-${original.ref}')),
      );
      await tester.pump();
      expect(find.text(l.spacePostCommentEditing), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('space-post-comment-composer')),
        'Corrected first comment',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('space-post-comment-send')));
      await tester.pumpAndSettle();
      expect(find.text('First comment'), findsNothing);
      expect(find.text('Corrected first comment'), findsOneWidget);
      expect(find.text(l.spacePostCommentEdited), findsOneWidget);
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('space-post-comment-composer')),
            )
            .controller
            ?.text,
        'Preserved draft',
      );
      final first = (await service.spacePostCommentsOf(
        spaceId,
        post.postId,
      )).single;
      expect(first.ref, original.ref);
      expect(first.edited, isTrue);
      await tester.tap(
        find.byKey(ValueKey('space-post-comment-reply-${first.ref}')),
      );
      await tester.pump();
      expect(
        find.text(l.spacePostCommentReplyingTo(first.author.short)),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey('space-post-comment-composer')),
        'Threaded reply',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('space-post-comment-public')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('space-post-comment-send')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('space-post-comment-attach')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('space-post-comment-media')),
        findsOneWidget,
      );
      expect(find.text('diagram.png'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('space-post-comment-send')));
      await tester.pumpAndSettle();

      final comments = await service.spacePostCommentsOf(spaceId, post.postId);
      expect(comments.map((comment) => comment.body), [
        'Corrected first comment',
        'Threaded reply',
        '',
      ]);
      expect(comments[1].replyTo, comments.first.ref);
      expect(await service.publicSpacePostCommentRefs(spaceId, post.postId), {
        comments[0].ref,
        comments[1].ref,
      });
      expect(
        comments.last.attachment?.toReferenceJson(),
        commentMedia.toReferenceJson(),
      );
      expect(find.text('Threaded reply'), findsOneWidget);
      expect(
        find.byKey(ValueKey('space-post-media-${commentMedia.contentId}')),
        findsOneWidget,
      );
      await tester.drag(
        find.byKey(const PageStorageKey('space-post-comments-list')),
        const Offset(0, 800),
      );
      await tester.pumpAndSettle();
      expect(find.text(l.spacePostCommentsCount(3)), findsOneWidget);
      expect(await service.referencedContentIds(spaceId), contains('f' * 64));
      expect(await service.messagesOf(spaceId), isEmpty);
      expect(
        await service.messagesOf(
          spaceId,
          channelId: defaultSpaceChannelId(spaceId),
        ),
        isEmpty,
      );
      expect((await service.listGroups()), isEmpty);

      final deletedRef = comments.first.ref;
      final menu = find.byKey(ValueKey('space-post-comment-menu-$deletedRef'));
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.spacePostCommentDelete).last);
      await tester.pumpAndSettle();
      expect(find.text(l.spacePostCommentDeleteTitle), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('space-post-comment-delete-confirm')),
      );
      await tester.pumpAndSettle();
      expect(
        (await service.spacePostCommentsOf(
          spaceId,
          post.postId,
        )).map((comment) => comment.ref),
        isNot(contains(deletedRef)),
      );
      expect(
        (await service.spacePostCommentsOf(
          spaceId,
          post.postId,
        )).map((comment) => comment.body),
        ['Threaded reply', ''],
      );
      expect(find.text('Corrected first comment'), findsNothing);
    },
  );

  testWidgets('Space comments back button returns to the previous screen', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final service = GroupService(storage, _Signer(_id(18)));
    final spaceId = await service.createSpace(
      'Back navigation',
      visibility: SpaceVisibility.public,
    );
    final post = (await service.publishSpacePost(
      spaceId,
      title: 'Back navigation post',
      body: '',
      broadcast: false,
    ))!;
    final commentsPath =
        '/space/${spaceId.hex}/comments?post='
        '${Uri.encodeQueryComponent(post.postId)}';
    final router = GoRouter(
      initialLocation: '/feed',
      routes: [
        GoRoute(
          path: '/feed',
          builder: (context, _) => Scaffold(
            body: TextButton(
              key: const ValueKey('open-comments'),
              onPressed: () => context.push(commentsPath),
              child: const Text('Feed'),
            ),
          ),
        ),
        GoRoute(
          path: '/space/:id/comments',
          builder: (_, state) => SpacePostCommentsScreen(
            spaceIdHex: state.pathParameters['id']!,
            postId: state.uri.queryParameters['post']!,
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(_routerHost(service, router, storage: storage));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('open-comments')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('space-post-comments-back')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('open-comments')), findsOneWidget);
    expect(find.byType(SpacePostCommentsScreen), findsNothing);
  });

  testWidgets(
    'Space comments direct-route fallback never strands the user',
    (tester) async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final service = GroupService(storage, _Signer(_id(19)));
      final spaceId = await service.createSpace(
        'Back fallback',
        visibility: SpaceVisibility.public,
      );
      final post = (await service.publishSpacePost(
        spaceId,
        title: 'Fallback post',
        body: '',
        broadcast: false,
      ))!;
      final router = GoRouter(
        initialLocation:
            '/space/${spaceId.hex}/comments?post='
            '${Uri.encodeQueryComponent(post.postId)}',
        routes: [
          GoRoute(
            path: '/home',
            builder: (_, _) => const Scaffold(body: Text('Home anchor')),
          ),
          GoRoute(
            path: '/space/:id/posts',
            builder: (_, state) =>
                SpacePostsScreen(spaceIdHex: state.pathParameters['id']!),
          ),
          GoRoute(
            path: '/space/:id/comments',
            builder: (_, state) => SpacePostCommentsScreen(
              spaceIdHex: state.pathParameters['id']!,
              postId: state.uri.queryParameters['post']!,
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(_routerHost(service, router, storage: storage));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('space-post-comments-back')));
      await tester.pumpAndSettle();

      // The fallback lands on the REAL publications screen with the stack
      // rooted at home — the screen must show a live back arrow, not become
      // the dead end it used to be (title with no leading, canPop false).
      expect(find.byType(SpacePostsScreen), findsOneWidget);
      expect(find.text('Fallback post'), findsOneWidget);
      expect(find.byType(SpacePostCommentsScreen), findsNothing);
      expect(router.canPop(), isTrue);
      expect(find.byKey(const ValueKey('space-posts-back')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('space-posts-back')));
      await tester.pumpAndSettle();
      expect(find.text('Home anchor'), findsOneWidget);
      expect(find.byType(SpacePostsScreen), findsNothing);
    },
  );

  testWidgets(
    'Publications screen on a bare direct route still offers a way home',
    (tester) async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final service = GroupService(storage, _Signer(_id(19)));
      final spaceId = await service.createSpace(
        'Deep link posts',
        visibility: SpaceVisibility.public,
      );
      final router = GoRouter(
        initialLocation: '/space/${spaceId.hex}/posts',
        routes: [
          GoRoute(
            path: '/home',
            builder: (_, _) => const Scaffold(body: Text('Home anchor')),
          ),
          GoRoute(
            path: '/space/:id/posts',
            builder: (_, state) =>
                SpacePostsScreen(spaceIdHex: state.pathParameters['id']!),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(_routerHost(service, router, storage: storage));
      await tester.pumpAndSettle();
      expect(find.byType(SpacePostsScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('space-posts-back')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('space-posts-back')));
      await tester.pumpAndSettle();
      expect(find.text('Home anchor'), findsOneWidget);
    },
  );

  testWidgets(
    'Publications error surface for an unknown space still offers a way home',
    (tester) async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final service = GroupService(storage, _Signer(_id(19)));
      // A stale deep link (left/unknown space) renders the failure body; it
      // must keep a live back affordance instead of a bare dead-end screen.
      final router = GoRouter(
        initialLocation: '/space/${_id(88).hex}/posts',
        routes: [
          GoRoute(
            path: '/home',
            builder: (_, _) => const Scaffold(body: Text('Home anchor')),
          ),
          GoRoute(
            path: '/space/:id/posts',
            builder: (_, state) =>
                SpacePostsScreen(spaceIdHex: state.pathParameters['id']!),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(_routerHost(service, router, storage: storage));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('space-posts-back')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('space-posts-back')));
      await tester.pumpAndSettle();
      expect(find.text('Home anchor'), findsOneWidget);
    },
  );

  testWidgets('Space hub on a bare direct route still offers a way home', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final service = GroupService(storage, _Signer(_id(19)));
    final spaceId = await service.createSpace(
      'Deep link hub',
      visibility: SpaceVisibility.public,
    );
    final router = GoRouter(
      initialLocation: '/space/${spaceId.hex}',
      routes: [
        GoRoute(
          path: '/home',
          builder: (_, _) => const Scaffold(body: Text('Home anchor')),
        ),
        GoRoute(
          path: '/space/:id',
          builder: (_, state) =>
              SpaceScreen(spaceIdHex: state.pathParameters['id']!),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(_routerHost(service, router, storage: storage));
    await tester.pumpAndSettle();
    expect(find.byType(SpaceScreen), findsOneWidget);
    expect(find.byKey(const ValueKey('space-screen-back')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('space-screen-back')));
    await tester.pumpAndSettle();
    expect(find.text('Home anchor'), findsOneWidget);
  });

  testWidgets(
    'Space hub error surface for an unknown space still offers a way home',
    (tester) async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final service = GroupService(storage, _Signer(_id(19)));
      // A stale deep link (left/unknown space) renders the failure body; it
      // must keep a live back affordance instead of a bare dead-end screen.
      final router = GoRouter(
        initialLocation: '/space/${_id(88).hex}',
        routes: [
          GoRoute(
            path: '/home',
            builder: (_, _) => const Scaffold(body: Text('Home anchor')),
          ),
          GoRoute(
            path: '/space/:id',
            builder: (_, state) =>
                SpaceScreen(spaceIdHex: state.pathParameters['id']!),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(_routerHost(service, router, storage: storage));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('space-screen-back')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('space-screen-back')));
      await tester.pumpAndSettle();
      expect(find.text('Home anchor'), findsOneWidget);
    },
  );

  testWidgets(
    'Public comments direct-route fallback roots the public feed at home',
    (tester) async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final service = GroupService(storage, _Signer(_id(19)));
      // No subscription on purpose: even the failure surfaces of both public
      // screens must keep a live back affordance on a bare direct route.
      final spaceId = _id(77);
      final router = GoRouter(
        initialLocation: '/space/${spaceId.hex}/public-comments?post=p1',
        routes: [
          GoRoute(
            path: '/home',
            builder: (_, _) => const Scaffold(body: Text('Home anchor')),
          ),
          GoRoute(
            path: '/space/:id/public-posts',
            builder: (_, state) => PublicSpacePostsScreen(
              spaceIdHex: state.pathParameters['id']!,
              initialPostId: state.uri.queryParameters['post'],
            ),
          ),
          GoRoute(
            path: '/space/:id/public-comments',
            builder: (_, state) => PublicSpacePostCommentsScreen(
              spaceIdHex: state.pathParameters['id']!,
              postId: state.uri.queryParameters['post'] ?? '',
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(_routerHost(service, router, storage: storage));
      await tester.pumpAndSettle();
      expect(find.byType(PublicSpacePostCommentsScreen), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('public-space-comments-back')),
      );
      await tester.pumpAndSettle();

      expect(find.byType(PublicSpacePostsScreen), findsOneWidget);
      expect(router.canPop(), isTrue);
      expect(
        find.byKey(const ValueKey('public-space-posts-back')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('public-space-posts-back')));
      await tester.pumpAndSettle();
      expect(find.text('Home anchor'), findsOneWidget);
    },
  );

  testWidgets(
    'Space publication composer persists, publishes and edits shared media refs',
    (tester) async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final service = GroupService(storage, _Signer(_id(12)));
      final spaceId = await service.createSpace(
        'Media writers',
        visibility: SpaceVisibility.public,
      );
      final media = MediaObject(
        contentId: 'a' * 64,
        kind: 'image',
        name: 'release.png',
        mimeType: 'image/png',
        size: 42,
      );
      final screen = SpacePostsScreen(
        spaceIdHex: spaceId.hex,
        mediaPicker: (_) async => (media: [media], rejected: 0),
      );

      await tester.pumpWidget(_host(service, screen, storage: storage));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.edit_outlined));
      await tester.pumpAndSettle();
      final attach = find.byKey(const ValueKey('space-post-attach-media'));
      await tester.ensureVisible(attach);
      await tester.pumpAndSettle();
      await tester.tap(attach);
      await tester.pumpAndSettle();
      expect(find.text('release.png'), findsOneWidget);
      await tester.tap(
        find.text(
          AppL10n.of(
            tester.element(find.byType(SpacePostsScreen)),
          ).actionCancel,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        (await service.spacePostDraft(spaceId))?.media.single.name,
        'release.png',
      );

      await tester.tap(find.byIcon(Icons.edit_outlined));
      await tester.pumpAndSettle();
      expect(find.text('release.png'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('space-post-publish')));
      await tester.pumpAndSettle();
      final published = (await service.postsOf(spaceId)).single;
      expect(published.media.single.contentId, media.contentId);
      expect(
        find.byKey(ValueKey('space-post-media-${media.contentId}')),
        findsOneWidget,
      );
      expect(await service.spacePostDraft(spaceId), isNull);

      final menu = find.byKey(ValueKey('space-post-menu-${published.postId}'));
      await tester.ensureVisible(menu);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(SpacePostsScreen)));
      await tester.tap(find.text(l.spacePostEdit));
      await tester.pumpAndSettle();
      tester
          .widget<InputChip>(
            find.byKey(ValueKey('space-post-draft-media-${media.contentId}')),
          )
          .onDeleted!();
      await tester.enterText(
        find.byKey(const ValueKey('space-post-body-field')),
        'Text replacement',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('space-post-save-edit')));
      await tester.pumpAndSettle();
      final edited = (await service.postsOf(spaceId)).single;
      expect(edited.body, 'Text replacement');
      expect(edited.media, isEmpty);
      expect(await service.referencedContentIds(spaceId), isEmpty);
    },
  );

  testWidgets(
    'Space composer schedules locally and exposes publish-now and cancel controls',
    (tester) async {
      final storage = FaultedGroupPublicationStorage();
      await storage.open(password: 'pw', createIfMissing: true);
      final service = _ScheduleReadFixture(storage, _Signer(_id(20)));
      final spaceId = await service.createSpace(
        'Scheduled writers',
        visibility: SpaceVisibility.public,
      );
      final dueAt =
          DateTime.now().millisecondsSinceEpoch +
          const Duration(hours: 2).inMilliseconds;
      expect(
        await service.saveSpacePostDraft(
          spaceId,
          title: 'Planned release',
          body: 'Publish from the encrypted local queue',
          type: SpacePostType.article,
          scheduledAtMs: dueAt,
        ),
        isTrue,
      );

      await tester.pumpWidget(
        _host(
          service,
          SpacePostsScreen(spaceIdHex: spaceId.hex),
          storage: storage,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.edit_outlined));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('space-post-pick-schedule')),
        findsOneWidget,
      );
      storage.refuseDraftRemoval = true;
      await tester.tap(find.byKey(const ValueKey('space-post-publish')));
      await tester.pumpAndSettle();

      expect(await service.postsOf(spaceId), isEmpty);
      final scheduled = (await service.scheduledSpacePosts(spaceId)).single;
      expect(scheduled.title, 'Planned release');
      expect(scheduled.fromDraft, isTrue);
      expect(
        find.byKey(const ValueKey('space-posts-scheduled-panel')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('space-post-scheduled-${scheduled.id}')),
        findsOneWidget,
      );

      final l = AppL10n.of(tester.element(find.byType(SpacePostsScreen)));
      service.refuseReads = true;
      service.changes.value++;
      await tester.pumpAndSettle();
      expect(find.text(l.spacePostScheduledReadFailed), findsOneWidget);
      expect(find.byIcon(Icons.edit_outlined), findsOneWidget);
      service.refuseReads = false;
      await tester.tap(
        find.byKey(const ValueKey('space-post-retry-scheduled')),
      );
      await tester.pumpAndSettle();
      expect(find.text(l.spacePostScheduledReadFailed), findsNothing);
      await tester.tap(
        find.byKey(ValueKey('space-post-scheduled-menu-${scheduled.id}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.spacePostPublishNow));
      await tester.pumpAndSettle();
      expect(await service.scheduledSpacePosts(spaceId), isEmpty);
      expect((await service.postsOf(spaceId)).single.title, 'Planned release');
      expect(
        await storage.loadFile('space.post-draft.v1:${spaceId.hex}'),
        isNotNull,
      );

      await tester.tap(find.byIcon(Icons.edit_outlined));
      await tester.pumpAndSettle();
      final composer = find.byKey(const ValueKey('space-post-body-field'));
      expect(tester.widget<TextField>(composer).controller?.text, isEmpty);
      expect(
        find.byKey(const ValueKey('space-post-clear-schedule')),
        findsNothing,
      );
      storage.refuseDraftRemoval = false;
      await tester.tap(find.text(l.actionCancel));
      await tester.pumpAndSettle();
      expect(await service.postsOf(spaceId), hasLength(1));

      final cancelCandidate = await service.scheduleSpacePost(
        spaceId,
        body: 'Cancel from the visible queue',
        scheduledAtMs: dueAt + 1,
      );
      expect(cancelCandidate, isNotNull);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(
          ValueKey('space-post-scheduled-menu-${cancelCandidate!.id}'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.spacePostCancelSchedule));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('space-post-cancel-schedule-confirm')),
      );
      await tester.pumpAndSettle();
      expect(await service.scheduledSpacePosts(spaceId), isEmpty);
    },
  );

  testWidgets(
    'Space voice composer records into MediaObject and keeps it in the draft',
    (tester) async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final service = GroupService(storage, _Signer(_id(13)));
      final spaceId = await service.createSpace(
        'Voice writers',
        visibility: SpaceVisibility.public,
      );
      VoiceClip? captured;
      final recorders = <_SpaceVoiceRecorder>[];
      final screen = SpacePostsScreen(
        spaceIdHex: spaceId.hex,
        voiceMediaRegistrar: (clip) async {
          captured = clip;
          return MediaObject(
            contentId: 'b' * 64,
            kind: 'voice',
            name: 'voice.vop1',
            mimeType: 'audio/x-veil-vop1',
            size: clip.bytes.length,
            durationMs: clip.durationMs,
          );
        },
      );

      await tester.pumpWidget(
        _host(
          service,
          screen,
          storage: storage,
          voiceRecorderFactory: () {
            final recorder = _SpaceVoiceRecorder();
            recorders.add(recorder);
            return recorder;
          },
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.edit_outlined));
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(SpacePostsScreen)));
      await tester.tap(find.byKey(const ValueKey('space-post-type-field')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.spacePostTypeVoiceMessage));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('space-post-record-voice')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('space-post-record-voice')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        find.byKey(const ValueKey('space-post-use-voice-recording')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('space-post-use-voice-recording')),
      );
      await tester.pumpAndSettle();

      expect(captured?.bytes, [1, 3, 5, 7]);
      expect(captured?.durationMs, 1750);
      expect(recorders.single.disposed, isTrue);
      expect(find.text('voice.vop1'), findsOneWidget);
      await tester.tap(find.text(l.actionCancel));
      await tester.pumpAndSettle();
      final draft = await service.spacePostDraft(spaceId);
      expect(draft?.type, SpacePostType.voiceMessage);
      expect(draft?.media.single.kind, 'voice');
      expect(draft?.media.single.durationMs, 1750);
    },
  );

  testWidgets(
    'Space short-video composer cancels cleanly then attaches a video note',
    (tester) async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final service = GroupService(storage, _Signer(_id(14)));
      final spaceId = await service.createSpace(
        'Short video writers',
        visibility: SpaceVisibility.public,
      );
      var registrations = 0;
      final recorders = <_SpaceVnoteRecorder>[];
      final screen = SpacePostsScreen(
        spaceIdHex: spaceId.hex,
        vnoteMediaRegistrar: (clip) async {
          registrations++;
          return MediaObject(
            contentId: 'c' * 64,
            kind: 'vnote',
            name: 'vnote.vn01',
            mimeType: 'video/x-veil-vnote',
            size: clip.bytes.length,
            durationMs: clip.durationMs,
          );
        },
      );

      await tester.pumpWidget(
        _host(
          service,
          screen,
          storage: storage,
          vnoteRecorderFactory: () {
            final recorder = _SpaceVnoteRecorder();
            recorders.add(recorder);
            return recorder;
          },
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.edit_outlined));
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(SpacePostsScreen)));
      await tester.tap(find.byKey(const ValueKey('space-post-type-field')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.spacePostTypeShortVideo));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('space-post-record-vnote')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(
        find.byKey(const ValueKey('space-post-cancel-vnote-recording')),
      );
      await tester.pumpAndSettle();
      expect(registrations, 0);
      expect(recorders.single.disposed, isTrue);

      await tester.tap(find.byKey(const ValueKey('space-post-record-vnote')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(
        find.byKey(const ValueKey('space-post-use-vnote-recording')),
      );
      await tester.pumpAndSettle();
      expect(registrations, 1);
      expect(recorders, hasLength(2));
      expect(recorders.last.disposed, isTrue);
      expect(find.text('vnote.vn01'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('space-post-publish')));
      await tester.pumpAndSettle();
      final post = (await service.postsOf(spaceId)).single;
      expect(post.type, SpacePostType.shortVideo);
      expect(post.media.single.kind, 'vnote');
      expect(post.media.single.durationMs, 2400);
    },
  );

  testWidgets(
    'non-author can submit a signed report from the publication menu',
    (tester) async {
      final owner = _id(30);
      final reporter = _id(31);
      final ownerStorage = FakeHvContainer().storage();
      final reporterStorage = FakeHvContainer().storage();
      await ownerStorage.open(password: 'pw', createIfMissing: true);
      await reporterStorage.open(password: 'pw', createIfMissing: true);
      final ownerService = GroupService(ownerStorage, _Signer(owner));
      var sent = 0;
      final reporterService = GroupService(
        reporterStorage,
        _Signer(reporter),
        sendSpaceAbuseReport: (peer, reportId, reportJson) async {
          expect(peer, owner);
          expect(reportId, isNotEmpty);
          expect(reportJson, contains('xveil.space.abuse-report'));
          sent++;
        },
      );
      addTearDown(ownerService.dispose);
      addTearDown(reporterService.dispose);

      final spaceId = await ownerService.createSpace(
        'Reportable posts',
        visibility: SpaceVisibility.public,
      );
      expect(
        await ownerService.addControlOp(
          spaceId,
          ControlOp.addMember,
          target: reporter,
          role: GroupRole.member,
        ),
        isTrue,
      );
      final post = await ownerService.publishSpacePost(
        spaceId,
        body: 'Review this publication',
        broadcast: false,
      );
      expect(post, isNotNull);
      expect(
        await reporterService.ingestSnapshot(
          ownerService.snapshotJson(
            (await ownerService.load(spaceId))!,
            recipient: reporter,
          ),
        ),
        isTrue,
      );

      await tester.pumpWidget(
        _host(
          reporterService,
          SpacePostsScreen(spaceIdHex: spaceId.hex),
          storage: reporterStorage,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('space-post-menu-${post!.postId}')));
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(SpacePostsScreen)));
      await tester.tap(find.text(l.spaceAbuseReportAction));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('space-abuse-report-category')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('space-abuse-report-submit')));
      await tester.pumpAndSettle();

      expect(sent, 1);
      final outgoing =
          (await reporterService.outgoingSpaceAbuseReports()).single;
      expect(outgoing.report.postId, post.postId);
      expect(outgoing.report.target.author, owner);
      expect(find.text(l.spaceAbuseReportSent), findsOneWidget);
    },
  );

  testWidgets(
    'moderation inbox renders and signs an immutable report decision',
    (tester) async {
      final owner = _id(32);
      final reporter = _id(33);
      final ownerStorage = FakeHvContainer().storage();
      final reporterStorage = FakeHvContainer().storage();
      await ownerStorage.open(password: 'pw', createIfMissing: true);
      await reporterStorage.open(password: 'pw', createIfMissing: true);
      var decisionsSent = 0;
      final ownerService = GroupService(
        ownerStorage,
        _Signer(owner),
        sendSpaceAbuseReportDecision: (peer, reportId, decisionJson) async {
          expect(peer, reporter);
          expect(reportId, isNotEmpty);
          expect(decisionJson, contains('xveil.space.abuse-report-decision'));
          decisionsSent++;
        },
      );
      late final GroupService reporterService;
      reporterService = GroupService(
        reporterStorage,
        _Signer(reporter),
        sendSpaceAbuseReport: (peer, reportId, reportJson) async {
          expect(
            await ownerService.receiveSpaceAbuseReport(reporter, reportJson),
            isTrue,
          );
        },
      );
      addTearDown(ownerService.dispose);
      addTearDown(reporterService.dispose);

      final spaceId = await ownerService.createSpace(
        'Moderator inbox',
        visibility: SpaceVisibility.public,
      );
      expect(
        await ownerService.addControlOp(
          spaceId,
          ControlOp.addMember,
          target: reporter,
          role: GroupRole.member,
        ),
        isTrue,
      );
      final post = await ownerService.publishSpacePost(
        spaceId,
        body: 'Reported material',
        broadcast: false,
      );
      expect(post, isNotNull);
      expect(
        await reporterService.ingestSnapshot(
          ownerService.snapshotJson(
            (await ownerService.load(spaceId))!,
            recipient: reporter,
          ),
        ),
        isTrue,
      );
      expect(
        await reporterService.reportSpaceContent(
          spaceId,
          post!.postId,
          category: SpaceAbuseCategory.spam,
          details: 'Repeated promotion',
        ),
        isTrue,
      );
      final incoming = (await ownerService.incomingSpaceAbuseReports()).single;

      await tester.pumpWidget(
        _host(
          ownerService,
          SpaceModerationScreen(spaceIdHex: spaceId.hex),
          storage: ownerStorage,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          ValueKey('space-abuse-report-incoming-${incoming.report.reportId}'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(
          ValueKey('space-abuse-report-open-${incoming.report.reportId}'),
        ),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(
          ValueKey('space-abuse-report-review-${incoming.report.reportId}'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('space-abuse-report-decision-reason')),
        'No policy violation',
      );
      await tester.tap(find.byKey(const ValueKey('space-abuse-report-decide')));
      await tester.pumpAndSettle();

      expect(decisionsSent, 1);
      final reviewed = (await ownerService.incomingSpaceAbuseReports()).single;
      expect(reviewed.decision?.outcome, SpaceAbuseReportOutcome.dismissed);
      expect(reviewed.decision?.reason, 'No policy violation');
      final l = AppL10n.of(tester.element(find.byType(SpaceModerationScreen)));
      expect(find.textContaining(l.spaceAbuseReportDismissed), findsOneWidget);
    },
  );
}
