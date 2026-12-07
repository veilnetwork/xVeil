import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/storage/storage.dart';
import '../domain/cloud.dart';
import '../domain/media_library.dart';
import '../domain/space_post.dart';
import '../domain/video_publication.dart';
import 'app_controller.dart';
import 'group_service_providers.dart';
import 'media_library_repository.dart';
import 'providers.dart';

/// Retain one writer per storage until the session owner drains it. Returning
/// to an already open identity must not create another writer while its first
/// import is still unwinding.
final _mediaLibraryOwnersProvider = Provider((ref) {
  final owners = Map<Storage, MediaLibraryRepository>.identity();
  ref.onDispose(() {
    for (final owner in owners.values) {
      unawaited(owner.close());
    }
  });
  return owners;
});

final mediaLibraryRepositoryProvider = Provider<MediaLibraryRepository?>((ref) {
  if (ref.watch(sessionWorkIdentityProvider) == null) return null;
  final storage = ref.watch(storageProvider);
  if (!storage.isOpen) return null;
  final owners = ref.watch(_mediaLibraryOwnersProvider);
  final existing = owners[storage];
  if (existing != null) return existing;
  final repository = MediaLibraryRepository(storage);
  owners[storage] = repository;
  ref.read(sessionServiceOwnerProvider).register(() async {
    await repository.close();
    if (identical(owners[storage], repository)) owners.remove(storage);
  });
  return repository;
});

final mediaLibrarySnapshotProvider =
    StreamProvider.autoDispose<MediaLibrarySnapshot>((ref) async* {
      final repository = ref.watch(mediaLibraryRepositoryProvider);
      if (repository == null) {
        yield MediaLibrarySnapshot();
        return;
      }
      final ticks = StreamController<void>();
      final subscription = repository.changes.listen((_) {
        if (!ticks.isClosed) ticks.add(null);
      }, onDone: () => unawaited(ticks.close()));
      ref.onDispose(() {
        unawaited(subscription.cancel());
        unawaited(ticks.close());
      });
      yield await repository.read();
      await for (final _ in ticks.stream) {
        yield await repository.read();
      }
    });

/// A source reference carries its actual authorization context. A bare blob
/// ID cannot decide whether to fetch it through cloud or a channel.
class LibraryMediaEntry {
  const LibraryMediaEntry(
    this.item, {
    this.cloud,
    this.channel,
    this.videoPublication,
  });
  final LibraryMediaItem item;
  final CloudItem? cloud;
  final SpaceFeedItem? channel;
  final VideoPublicationDetails? videoPublication;
}

class LibraryChannelPage {
  LibraryChannelPage(
    Iterable<LibraryMediaEntry> entries, {
    required this.hasMore,
  }) : entries = List.unmodifiable(entries);
  final List<LibraryMediaEntry> entries;
  final bool hasMore;
}

List<LibraryMediaEntry> projectLibraryCloud(Iterable<CloudItem> items) => [
  for (final item in items)
    if (LibraryMediaItem.fromCloud(item) case final media?)
      LibraryMediaEntry(media, cloud: item),
];

List<LibraryMediaEntry> projectLibraryChannels(Iterable<SpaceFeedItem> posts) {
  final entries = <LibraryMediaEntry>[];
  for (final row in posts) {
    if (row.post.mediaHiddenByRetention) continue;
    final details = VideoPublicationDetails.fromPost(row.post);
    for (final attachment in row.post.media) {
      if (isVideoSupplement(attachment)) continue;
      final ownDetails = details?.video.contentId == attachment.contentId
          ? details
          : null;
      final media = LibraryMediaItem.fromChannel(
        channelId: row.spaceId.hex,
        channelName: row.spaceName,
        postId: row.post.postId,
        publishedAtMs: row.post.orderedAtMs,
        media: attachment,
        publicationTitle: ownDetails != null ? row.post.title : null,
        tags: ownDetails?.tags ?? const [],
      );
      if (media != null) {
        entries.add(
          LibraryMediaEntry(media, channel: row, videoPublication: ownDetails),
        );
      }
    }
  }
  return entries;
}

/// Read only the current admitted feed projection. Pagination walks the
/// signed-post cursor, including posts without media, so a page of text
/// publications can never silently terminate media browsing.
Future<LibraryChannelPage> readLibraryChannelPage(
  GroupService service,
  int postLimit,
) async {
  if (postLimit <= 0) throw ArgumentError.value(postLimit);
  final entries = <LibraryMediaEntry>[];
  final filter = SpaceFeedFilter.defaults();
  SpaceFeedCursor? before;
  var remaining = postLimit;
  while (remaining > 0) {
    final limit = min(remaining, 200);
    final posts = await service.spaceFeed(
      before: before,
      limit: limit,
      filter: filter,
    );
    entries.addAll(projectLibraryChannels(posts));
    if (posts.length < limit) {
      return LibraryChannelPage(entries, hasMore: false);
    }
    final cursor = SpaceFeedCursor.fromView(posts.last.post);
    if (before != null && cursor.compareTo(before) >= 0) {
      throw StateError('channel media cursor did not advance');
    }
    before = cursor;
    remaining -= posts.length;
  }
  return LibraryChannelPage(entries, hasMore: true);
}

/// One live projection per requested depth. Coalesce ticks while reading;
/// a burst of network mutations must not queue an unbounded number of scans.
final mediaLibraryChannelsProvider = StreamProvider.autoDispose
    .family<LibraryChannelPage, int>((ref, postLimit) async* {
      final service = ref.watch(groupServiceProvider);
      if (service == null) {
        yield LibraryChannelPage([], hasMore: false);
        return;
      }
      final ticks = StreamController<void>();
      var pending = false;
      void changed() {
        if (!pending && !ticks.isClosed) {
          pending = true;
          ticks.add(null);
        }
      }

      service.changes.addListener(changed);
      var retired = false;
      ref.onDispose(() {
        retired = true;
        service.changes.removeListener(changed);
        unawaited(ticks.close());
      });
      yield await readLibraryChannelPage(service, postLimit);
      await for (final _ in ticks.stream) {
        if (retired) break;
        pending = false;
        yield await readLibraryChannelPage(service, postLimit);
      }
    });
