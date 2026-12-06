import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/archive_spool_cleanup.dart';
import 'package:xveil/data/storage/on_disk_blob_store.dart';
import 'package:xveil/data/veil_stack.dart';

void main() {
  late Directory root;
  const dead = 12341;
  const live = 12342;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('xveil-spool-cleanup-test-');
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });

  Future<RuntimeDirLease> spool(int owner) async {
    final lease = await RuntimeDirLease.acquire(
      root.path,
      prefix: archiveSpoolPrefix(owner),
    );
    final blobs = OnDiskBlobStore(Directory(lease.path));
    await blobs.storePiece(
      'payload',
      Uint8List(32),
      0,
      Uint8List.fromList([1, 2, 3]),
    );
    return lease;
  }

  Future<int> sweep({
    bool? Function(int)? alive,
    DateTime Function()? now,
    int self = 1,
  }) => sweepStaleArchiveSpools(
    root.path,
    selfPid: self,
    pidAlive: alive ?? (_) => false,
    now: now,
  );

  test('reclaims only abandoned encrypted staging made by the app', () async {
    final abandoned = await spool(dead);
    final active = await spool(live);
    final current = await spool(1);
    final unrelated = await Directory(
      '${root.path}/ordinary-directory',
    ).create();
    final file = await File(
      '${unrelated.path}/notes.txt',
    ).writeAsString('keep');
    // A crash between temporary piece creation and publication.
    final pending = await Directory(
      '${abandoned.path}/payload',
    ).createTemp('.piece-');
    await File('${pending.path}/data').writeAsBytes([1, 2, 3]);

    expect(await sweep(alive: (owner) => owner == live), 1);
    expect(await Directory(abandoned.path).exists(), false);
    expect(await Directory(active.path).exists(), true);
    expect(await Directory(current.path).exists(), true);
    expect(await file.readAsString(), 'keep');
  });

  test(
    'unknown liveness preserves a fresh spool and reclaims stale ones',
    () async {
      final abandoned = await spool(dead);
      expect(await sweep(alive: (_) => null), 0);
      expect(await Directory(abandoned.path).exists(), true);
      expect(
        await sweep(
          alive: (_) => null,
          now: () => DateTime.now().add(const Duration(days: 2)),
        ),
        1,
      );
      expect(await Directory(abandoned.path).exists(), false);
    },
  );

  test(
    'an owner that becomes live during inventory is not reclaimed',
    () async {
      final abandoned = await spool(dead);
      var checks = 0;
      expect(await sweep(alive: (_) => checks++ != 0), 0);
      expect(await Directory(abandoned.path).exists(), true);
    },
  );

  test('marker modified during inventory stops cleanup', () async {
    final abandoned = await spool(dead);
    final marker = File('${abandoned.path}/$kRuntimeDirMarker');
    var checks = 0;
    expect(
      await sweep(
        alive: (_) {
          if (checks++ == 1) {
            marker.setLastModifiedSync(
              DateTime.now().add(const Duration(seconds: 10)),
            );
          }
          return false;
        },
      ),
      0,
    );
    expect(await File('${abandoned.path}/payload/p0').exists(), true);
  });

  test('missing or damaged markers leave all contents untouched', () async {
    final missing = await spool(dead);
    final damaged = await spool(dead);
    await File('${missing.path}/$kRuntimeDirMarker').delete();
    await File(
      '${damaged.path}/$kRuntimeDirMarker',
    ).writeAsString('incomplete');
    expect(await sweep(), 0);
    for (final lease in [missing, damaged]) {
      expect(await File('${lease.path}/payload/p0').exists(), true);
    }
  });

  test('an unexpected file prevents the entire stale spool cleanup', () async {
    final abandoned = await spool(dead);
    final note = await File(
      '${abandoned.path}/payload/notes.txt',
    ).writeAsString('keep');
    expect(await sweep(), 0);
    expect(await note.readAsString(), 'keep');
    expect(await File('${abandoned.path}/payload/p0').exists(), true);
    expect(await File('${abandoned.path}/$kRuntimeDirMarker').exists(), true);
  });
}
