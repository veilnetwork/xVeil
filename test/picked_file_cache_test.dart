import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/boot_session_clock.dart';
import 'package:xveil/data/picked_file_cache.dart';

import 'support/clock_stand_cases.dart';
import 'support/precise_file_time.dart';

void main() {
  late Directory root;
  var uptime = const Duration(days: 2);
  BootSessionClock clock([String marker = 'a']) =>
      BootSessionClock(marker * 64, () => uptime);

  Future<File> pick(String name, int size, DateTime modified) async {
    final dir = await Directory('${root.path}/$name').create();
    final file = File('${dir.path}/attachment.bin');
    await file.writeAsBytes(List.filled(size, 1));
    await file.setLastModified(modified);
    // The old sweeper used the top-level directory's mtime, not only the
    // selected file's date. Set both in the real filesystem fixture.
    if (!Platform.isWindows) {
      await setPreciseFileTime(File(dir.path), modified.millisecondsSinceEpoch);
      expect(
        (await dir.stat()).modified.millisecondsSinceEpoch,
        modified.millisecondsSinceEpoch,
      );
    }
    return file;
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('xveil-picked-age-');
    uptime = const Duration(days: 2);
  });
  tearDown(() async => root.delete(recursive: true));

  test(
    'first sweep protects copies at all requested calendar offsets',
    () async {
      final reference = DateTime.now();
      final files = <File>[];
      for (final offset in clockStandOffsets) {
        final file = await pick(
          '$offset',
          12,
          reference.add(Duration(seconds: offset)),
        );
        files.add(file);
      }
      expect(await sweepPickedFileCache(root, bootClock: clock()), 0);
      expect(files.every((file) => file.existsSync()), isTrue);
      // A different service instance in the same boot restores actual age,
      // regardless of the wall-clock dates attached to the copies.
      uptime += const Duration(hours: 24) - const Duration(milliseconds: 1);
      expect(await sweepPickedFileCache(root, bootClock: clock()), 0);
      expect(files.every((file) => file.existsSync()), isTrue);
      uptime += const Duration(milliseconds: 1);
      expect(
        await sweepPickedFileCache(root, bootClock: clock()),
        files.length,
      );
      expect(files.every((file) => !file.existsSync()), isTrue);
    },
  );

  test('reboot and unavailable uptime never prove elapsed age', () async {
    final file = await pick('copy', 12, DateTime.utc(2000));
    expect(await sweepPickedFileCache(root, bootClock: clock()), 0);
    uptime += const Duration(days: 7);
    expect(await sweepPickedFileCache(root, bootClock: clock('b')), 0);
    expect(await sweepPickedFileCache(root, bootClock: null), 0);
    expect(await file.exists(), isTrue);
  });

  test('a changed copy starts a new retention interval', () async {
    final file = await pick('copy', 12, DateTime.utc(2000));
    expect(await sweepPickedFileCache(root, bootClock: clock()), 0);
    uptime += const Duration(days: 2);
    await file.writeAsBytes(List.filled(15, 2));
    expect(await sweepPickedFileCache(root, bootClock: clock()), 0);
    expect(await file.readAsBytes(), List.filled(15, 2));
    uptime += const Duration(days: 1);
    expect(await sweepPickedFileCache(root, bootClock: clock()), 1);
    expect(await file.exists(), isFalse);
  });

  test('pressure eviction preserves the size budget without a clock', () async {
    final small = await pick('small', 10, DateTime.utc(2000));
    final large = await pick('large', 50, DateTime.utc(2050));
    expect(await sweepPickedFileCache(root, bootClock: null, maxBytes: 20), 1);
    expect(await small.exists(), isTrue);
    expect(await large.exists(), isFalse);
  });

  test(
    'pressure prefers the longer observed copy, not its calendar date',
    () async {
      final old = await pick('old', 20, DateTime.utc(2050));
      expect(await sweepPickedFileCache(root, bootClock: clock()), 0);
      uptime += const Duration(hours: 2);
      final fresh = await pick('fresh', 20, DateTime.utc(2000));
      expect(
        await sweepPickedFileCache(root, bootClock: clock(), maxBytes: 20),
        1,
      );
      expect(await old.exists(), isFalse);
      expect(await fresh.exists(), isTrue);
    },
  );
}
