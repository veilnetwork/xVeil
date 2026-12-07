import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/domain/cloud.dart';
import 'package:xveil/domain/space_post.dart';
import 'package:xveil/state/group_service.dart';
import 'package:xveil/state/media_library_providers.dart';

SpaceFeedItem row(int index, {bool hasMedia = false, bool hidden = false}) {
  final id = NodeId.fromHex('a' * 64);
  final post = SpacePost(
    spaceId: id,
    author: id,
    seq: index,
    prevHash: '',
    type: SpacePostType.post,
    visibility: SpacePostVisibility.members,
    title: '',
    body: '',
    policyVersion: 1,
    createdAtMs: index,
    publishedAtMs: index,
    signature: Uint8List(0),
    media: hasMedia
        ? [
            MediaObject(
              kind: 'video',
              name: 'film.mp4',
              mimeType: 'video/mp4',
              contentId: '1' * 64,
              size: 500,
            ),
          ]
        : [],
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

class _Feed implements GroupService {
  _Feed(this.rows);
  final List<SpaceFeedItem> rows;
  int calls = 0;

  @override
  Future<List<SpaceFeedItem>> spaceFeed({
    SpaceFeedCursor? before,
    int limit = 50,
    Set<SpacePostType>? types,
    SpaceFeedFilter? filter,
    bool? pinned,
  }) async {
    calls++;
    expect(limit, lessThanOrEqualTo(200));
    expect(filter?.isDefault, isTrue);
    return rows
        .where(
          (e) =>
              before == null ||
              SpaceFeedCursor.fromView(e.post).compareTo(before) < 0,
        )
        .take(limit)
        .toList();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('text-only pages do not hide older channel media', () async {
    final feed = _Feed([
      for (var i = 205; i > 3; i--) row(i),
      row(3, hasMedia: true, hidden: true),
      row(2, hasMedia: true),
      row(1, hasMedia: true),
    ]);
    final first = await readLibraryChannelPage(feed, 200);
    expect(first.entries, isEmpty);
    expect(first.hasMore, isTrue);
    final second = await readLibraryChannelPage(feed, 400);
    expect(second.hasMore, isFalse);
    expect(second.entries, hasLength(2));
    expect(second.entries.first.channel!.publicOnly, isTrue);
    expect(second.entries.first.item.postId, row(2).post.postId);
    expect(second.entries.first.item.key, isNot(second.entries.last.item.key));
    expect(feed.calls, 3);
  });

  test(
    'cloud projection retains the original logical item and rejects tombstones',
    () {
      CloudItem item(String id, bool deleted) => CloudItem(
        id: id,
        kind: CloudItemKind.file,
        name: 'song.mp3',
        contentId: '1' * 64,
        size: 500,
        createdAtMs: 1,
        modifiedAtMs: 3,
        revision: 2,
        deleted: deleted,
        mime: 'audio/mpeg',
      );
      final live = item('live', false);
      final projected = projectLibraryCloud([item('gone', true), live]);
      expect(projected.single.cloud, same(live));
      expect(projected.single.item.key, 'cloud:live');
      expect(projected.single.channel, isNull);
    },
  );
}
