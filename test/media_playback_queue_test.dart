import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/domain/media_playback_queue.dart';
import 'package:xveil/domain/media_library.dart';

LibraryQueueRef ref(String name) => LibraryQueueRef(name, 'cid-$name');

void main() {
  test('normal, repeat-one and repeat-all navigation differ', () {
    final queue = LibraryPlaybackQueue(
      entries: [ref('a'), ref('b'), ref('c')],
      startKey: 'b',
      options: const LibraryPlaybackOptions(),
    );
    expect(queue.canPrevious, isTrue);
    expect(queue.previous(), isTrue);
    expect(queue.current.key, 'a');
    expect(queue.previous(), isFalse);
    expect(queue.complete(), isTrue);
    expect(queue.current.key, 'b');
    queue.edit([
      'a',
      'b',
      'c',
    ], const LibraryPlaybackOptions(repeat: LibraryRepeat.one));
    expect(queue.complete(), isTrue);
    expect(queue.current.key, 'b');
    expect(queue.next(), isTrue);
    expect(queue.current.key, 'c');
    expect(queue.next(), isFalse);
    queue.edit([
      'a',
      'b',
      'c',
    ], const LibraryPlaybackOptions(repeat: LibraryRepeat.all));
    expect(queue.next(), isTrue);
    expect(queue.current.key, 'a');
    expect(queue.previous(), isTrue);
    expect(queue.current.key, 'c');
    expect(queue.complete(), isTrue);
    expect(queue.current.key, 'a');
  });

  test('shuffle preserves chosen entry and each item exactly once', () {
    final refs = [for (var i = 0; i < 8; i++) ref('$i')];
    final queue = LibraryPlaybackQueue(
      entries: refs,
      startKey: '5',
      options: const LibraryPlaybackOptions(shuffle: true),
      random: Random(8),
    );
    expect(queue.current.key, '5');
    final played = <String>[queue.current.key];
    while (queue.complete()) {
      played.add(queue.current.key);
    }
    expect(played.length, refs.length);
    expect(played.toSet(), refs.map((e) => e.key).toSet());
    expect(played, isNot(refs.map((e) => e.key).toList()));
  });

  test('editing order keeps current and cannot inject unknown revisions', () {
    final queue = LibraryPlaybackQueue(
      entries: [ref('a'), ref('b'), ref('c')],
      startKey: 'b',
      options: const LibraryPlaybackOptions(),
    );
    queue.edit(['c', 'b'], const LibraryPlaybackOptions());
    expect(queue.current.key, 'b');
    expect(queue.previous(), isTrue);
    expect(queue.current.key, 'c');
    expect(() => queue.edit(['b'], queue.options), throwsArgumentError);
    expect(() => queue.edit(['c', 'x'], queue.options), throwsArgumentError);
    expect(queue.current.key, 'c');
    expect(queue.entries.map((e) => e.key), ['c', 'b']);
  });

  test('saved queue preserves actual order, revision and current item', () {
    final options = const LibraryPlaybackOptions(
      shuffle: true,
      repeat: LibraryRepeat.all,
    );
    final old = LibraryQueueResume([ref('c'), ref('a'), ref('b')], 'a');
    final saved = LibraryQueueResume.fromJson(old.toJson());
    final queue = LibraryPlaybackQueue(
      entries: saved.entries,
      startKey: saved.currentKey,
      options: options,
      preserveOrder: true,
      random: Random(8),
    );
    expect(queue.entries.map((e) => e.key), ['c', 'a', 'b']);
    expect(queue.current.key, 'a');
    final replacement = LibraryMediaItem(
      key: 'a',
      kind: LibraryMediaKind.audio,
      source: LibraryMediaSource.cloud,
      title: 'Replacement',
      size: 42,
      modifiedAtMs: 1,
      contentId: 'new',
    );
    expect(queue.current.matches(replacement), isFalse);
    expect(
      () => LibraryQueueResume([ref('a'), ref('a')], 'a'),
      throwsFormatException,
    );
  });

  test('a single repeat-all item can repeat but has no manual navigation', () {
    final queue = LibraryPlaybackQueue(
      entries: [ref('a')],
      startKey: 'a',
      options: const LibraryPlaybackOptions(repeat: LibraryRepeat.all),
    );
    expect(queue.complete(), isTrue);
    expect(queue.current.key, 'a');
    expect(queue.canNext, isFalse);
    expect(queue.canPrevious, isFalse);
  });
}
