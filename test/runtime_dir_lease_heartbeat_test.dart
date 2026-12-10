import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/runtime_dir_sweep.dart';
import 'package:xveil/data/veil_stack.dart';

/// Keep the marker heartbeat compatible with existing leases, but require
/// process-exit evidence in the current sweeper.
void main() {
  late Directory base;

  setUp(() => base = Directory.systemTemp.createTempSync('xveil-lease'));
  tearDown(() {
    if (base.existsSync()) base.deleteSync(recursive: true);
  });

  test('a heartbeat moves the marker an idle owner never would', () async {
    final lease = await RuntimeDirLease.acquire(base.path);
    addTearDown(lease.release);
    final marker = File('${lease.path}/$kRuntimeDirMarker');

    // Where an idle owner would sit forever: the marker as written at
    // creation, and no I/O of its own to move anything else under the tree.
    final stale = DateTime.now().subtract(const Duration(hours: 30));
    marker.setLastModifiedSync(stale);
    expect(
      (await newestMtimeUnder(Directory(lease.path)))
          .isBefore(DateTime.now().subtract(const Duration(hours: 24))),
      isFalse,
      reason:
          'the directory itself is fresh here, so this fixture pins the '
          'MARKER moving and the sweep test pins what that is worth',
    );

    lease.touchLease();
    expect(
      marker.lastModifiedSync().isAfter(
        DateTime.now().subtract(const Duration(minutes: 1)),
      ),
      isTrue,
      reason:
          'the heartbeat is the only thing an idle owner has to say it is '
          'still there',
    );
  });

  test('unknown owner is preserved until an exit is confirmed', () async {
    final other = Directory('${base.path}/xveil-rt-999999')..createSync();
    await markRuntimeDirOwned(other.path);
    final marker = File('${other.path}/$kRuntimeDirMarker');
    marker.setLastModifiedSync(
      DateTime.now().subtract(const Duration(days: 3650)),
    );
    expect(
      await sweepStaleRuntimeDirs(
        base.path,
        pidAlive: (_) async => null,
      ),
      0,
    );
    expect(other.existsSync(), isTrue);
    expect(
      await sweepStaleRuntimeDirs(
        base.path,
        pidAlive: (_) async => false,
      ),
      1,
    );
    expect(other.existsSync(), isFalse);
  });
}
