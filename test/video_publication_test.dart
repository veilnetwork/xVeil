import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/domain/space_post.dart';
import 'package:xveil/domain/video_publication.dart';
import 'package:xveil/features/spaces/video_publication_media.dart';
import 'package:xveil/state/group_service.dart';
import 'package:xveil/state/messaging_core.dart';
import 'support/fake_hv_container.dart';
import 'package:xveil/state/media_library_providers.dart';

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
  size: 200,
  width: 128,
  height: 64,
);
final subtitle = MediaObject(
  kind: videoSubtitleKind,
  cid: '3' * 64,
  name: 'Русский.srt',
  mimeType: 'application/x-subrip',
  size: 50,
);

SpaceFeedItem row(
  List<MediaObject> media, {
  bool hidden = false,
  SpacePostType type = SpacePostType.video,
}) {
  final id = NodeId.fromHex('a' * 64);
  final post = SpacePost(
    spaceId: id,
    author: id,
    seq: 1,
    prevHash: '',
    type: type,
    visibility: SpacePostVisibility.members,
    title: 'A movie',
    body: 'Description\n\n#Кино #science_fiction',
    policyVersion: 1,
    createdAtMs: 1,
    publishedAtMs: 1,
    signature: Uint8List(0),
    media: media,
  );
  return SpaceFeedItem(
    spaceId: id,
    spaceName: 'Films',
    post: SpacePostView(
      root: post,
      effective: post,
      mediaHiddenByRetention: hidden,
    ),
    reactions: {},
    canDeletePost: false,
    canModeratePost: false,
    canManagePosts: false,
    publicOnly: true,
  );
}

class _Posts implements GroupService {
  _Posts(this.rows);
  List<SpacePostView> rows;
  @override
  Future<List<SpacePostView>> postsOf(NodeId spaceId) async => rows;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoNetwork implements MessagingService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('Unicode tags normalize and retain signed readable text', () {
    final tags = parseVideoTagInput(
      'Кино, SCIENCE fiction, кино, #música, 日本語',
    );
    expect(tags, ['Кино', 'SCIENCE_fiction', 'música', '日本語']);
    final body = composeVideoBody('Description', tags);
    expect(splitVideoBody(body).description, 'Description');
    expect(splitVideoBody(body).tags, tags);
    expect(splitVideoBody('Ordinary #hashtag in prose').tags, isEmpty);
    expect(() => parseVideoTagInput('bad/tag'), throwsFormatException);
    expect(
      () => parseVideoTagInput(List.generate(13, (i) => 'tag$i').join(',')),
      throwsFormatException,
    );
  });
  test(
    'supplements use the existing media reference codec and grant scope',
    () {
      final media = [video, cover, subtitle];
      expect(validVideoSupplements(SpacePostType.video, media), isTrue);
      for (final ref in media) {
        expect(
          MediaObject.fromReferenceJson(ref.toJson())!.toJson(),
          ref.toJson(),
        );
      }
      final entry = projectLibraryChannels([row(media)]).single;
      expect(entry.item.title, 'A movie');
      expect(entry.item.fileName, 'film.mp4');
      expect(entry.item.tags, ['Кино', 'science_fiction']);
      expect(entry.videoPublication!.cover, same(cover));
      expect(entry.videoPublication!.subtitles, [subtitle]);
      expect(entry.channel!.publicOnly, isTrue);
      expect(projectLibraryChannels([row(media, hidden: true)]), isEmpty);
      expect(
        VideoPublicationDetails.fromPost(row([video, video, cover]).post),
        isNull,
      );
      expect(
        VideoPublicationDetails.fromPost(
          row([video, cover], type: SpacePostType.post).post,
        ),
        isNull,
      );
      expect(
        validVideoSupplements(SpacePostType.video, [video, cover, cover]),
        isFalse,
      );
      expect(validVideoSupplements(SpacePostType.video, [subtitle]), isFalse);
    },
  );
  test(
    'held subtitles are loaded only under the current admitted post',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      try {
        final bytes = Uint8List.fromList(
          utf8.encode('1\n00:00:00,000 --> 00:00:05,000\nText\n'),
        );
        final caption = MediaObject(
          kind: videoSubtitleKind,
          cid: subtitle.cid,
          name: subtitle.name,
          mimeType: subtitle.mimeType,
          size: bytes.length,
        );
        await storage.storeFile(caption.cid!, bytes, name: caption.name!);
        final publication = row([video, caption]);
        final service = _Posts([publication.post]);
        var current = true;
        final option = videoPublicationSubtitleOptions(
          details: VideoPublicationDetails.fromPost(publication.post)!,
          service: service,
          messaging: _NoNetwork(),
          storage: storage,
          spaceId: publication.spaceId,
          postId: publication.post.postId,
          publicOnly: false,
          current: () => current,
        ).single;
        final cancel = Completer<void>();
        final loaded = await option.load(cancel.future);
        expect(loaded?.cues.single.text, 'Text');
        service.rows = [
          row([video, caption], hidden: true).post,
        ];
        expect(await option.load(cancel.future), isNull);
        service.rows = [
          row([video]).post,
        ];
        expect(await option.load(cancel.future), isNull);
        service.rows = [publication.post];
        current = false;
        expect(await option.load(cancel.future), isNull);
        cancel.complete();
      } finally {
        await storage.close();
      }
    },
  );
  testWidgets('cover is bounded generated PNG, not original file bytes', (
    tester,
  ) async {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg==',
    );
    final result = await tester.runAsync(() => prepareVideoCover(png));
    expect(result, isNotNull);
    expect(result!.width, 1);
    expect(result.height, 1);
    expect(result.bytes.length, lessThanOrEqualTo(maxVideoCoverBytes));
    expect(
      await tester.runAsync(
        () => prepareVideoCover(Uint8List.fromList([1, 2, 3])),
      ),
      isNull,
    );
  });
}
