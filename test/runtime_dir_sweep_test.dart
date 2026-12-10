import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/runtime_dir_sweep.dart';
import 'package:xveil/data/veil_stack.dart';

/// This exercises code that DELETES, recursively.
///
/// Every path in this file is built from [base], a directory created by
/// `createTemp` in `setUp` and removed in `tearDown`. `sweepStaleRuntimeDirs`
/// is never handed anything else, and it only ever lists that one directory
/// and removes direct children of it — so a mistake in this file cannot reach
/// past it even if every assertion below is wrong.
void main() {
  late Directory base;

  setUp(() async {
    base = await Directory.systemTemp.createTemp('xveil-sweep-test');
  });

  tearDown(() async {
    if (base.existsSync()) await base.delete(recursive: true);
  });

  /// One of OUR runtime directories, marker and all, exactly as
  /// `claimRuntimeDirUnder` leaves it.
  Future<Directory> ours(String name) async {
    final dir = Directory('${base.path}/$name');
    await dir.create();
    await File('${dir.path}/$kRuntimeDirMarker').writeAsString('mine');
    await File('${dir.path}/app.sock').writeAsString('socket');
    await File('${dir.path}/obfs4_psk.b64').writeAsString('PSK');
    return dir;
  }

  Future<int> sweep({int selfPid = 1}) => sweepStaleRuntimeDirs(
    base.path,
    selfPid: selfPid,
    singleInstanceHost: true,
  );

  test('a collision name is reaped, not skipped forever', () async {
    // `claimRuntimeDirUnder` appends `-<attempt>` when the pid-named directory
    // is taken. The sweeper parsed the whole tail as an integer, so a
    // collision name gave null — and null meant skip, on this launch and on
    // every launch after it. The sockets and the obfuscation key stayed on
    // disk permanently: a standing record that an identity ran here (audit
    // XV-14).
    final plain = await ours('xveil-rt-4321');
    final collided = await ours('xveil-rt-4321-1');
    final collidedAgain = await ours('xveil-rt-4321-17');

    expect(await sweep(), 3);
    expect(plain.existsSync(), isFalse);
    expect(
      collided.existsSync(),
      isFalse,
      reason: 'the collision name was skipped, and would be forever',
    );
    expect(collidedAgain.existsSync(), isFalse);
  });

  test('a directory claimed the way the debug hook claims one is reapable',
      () async {
    // The coupling that is easy to break and silent when broken.
    //
    // The debug hook now claims its OWN runtime dir on the boots that make
    // none — the config-file boot a stand uses — because it needs somewhere
    // owner-only to publish the per-run key. The tempting name is a
    // distinguishing one, `xveil-rt-<pid>-hook`, so a human reading /tmp can
    // tell whose it is. That name matches nothing in `_ourRuntimeDirName`, so
    // the directory (with the key inside it) would survive every launch
    // forever — the same permanent-record leak this file's first test is about.
    //
    // So the hook claims with the bare pid, and this pins the claim and the
    // sweep to each other rather than to a comment.
    final claimed = await claimRuntimeDirUnder(base.path, uniqueSuffix: '4321');
    await File('$claimed/soak.key').writeAsString('deadbeef');
    expect(Directory(claimed).existsSync(), isTrue);

    expect(await sweep(), 1);
    expect(
      Directory(claimed).existsSync(),
      isFalse,
      reason: 'the name the claim produces must be one the sweep recognises',
    );
  });

  test('a decorated runtime-dir name is NOT reaped', () async {
    // The positive control for the test above — without it, that one also
    // passes against a sweeper that deletes whatever it finds, and the point
    // being made (that the NAME is what carries the reapability) would be
    // untested. This is the outcome the hook avoids by not decorating.
    final decorated = await ours('xveil-rt-4321-hook');
    expect(await sweep(), 0);
    expect(decorated.existsSync(), isTrue);
  });

  test('a directory wearing our name without our marker is left alone',
      () async {
    // The other half, and the one that matters more: this code deletes
    // recursively, and matching on the NAME alone is how a sweeper becomes a
    // weapon. The base can be a shared /tmp or an operator's
    // XVEIL_RUNTIME_DIR, so anything able to create `xveil-rt-<dead pid>`
    // there could aim the delete wherever it liked.
    final impostor = Directory('${base.path}/xveil-rt-4321');
    await impostor.create();
    final bystander = File('${impostor.path}/somebody-elses-data');
    await bystander.writeAsString('important');

    // A neighbour that is not even nearly ours, to prove the sweep is not
    // simply inert.
    final mine = await ours('xveil-rt-9999-2');
    final unrelated = Directory('${base.path}/not-ours-at-all');
    await unrelated.create();
    final unrelatedFile = File('${base.path}/loose-file');
    await unrelatedFile.writeAsString('x');

    expect(await sweep(), 1);
    expect(mine.existsSync(), isFalse, reason: 'ours goes');
    expect(
      impostor.existsSync(),
      isTrue,
      reason: 'a directory we did not create was deleted on the strength of '
          'its name',
    );
    expect(bystander.existsSync(), isTrue);
    expect(unrelated.existsSync(), isTrue);
    expect(unrelatedFile.existsSync(), isTrue);
  });

  test('our own live directory is never taken, whichever name it wears',
      () async {
    final live = await ours('xveil-rt-777');
    final liveCollided = await ours('xveil-rt-777-3');
    final dead = await ours('xveil-rt-778');

    expect(await sweep(selfPid: 777), 1);
    expect(live.existsSync(), isTrue);
    expect(
      liveCollided.existsSync(),
      isTrue,
      reason: 'a collision name for the RUNNING pid is still the running pid',
    );
    expect(dead.existsSync(), isFalse);
  });

  test('a live pid keeps its directory on a multi-instance host', () async {
    final live = await ours('xveil-rt-4242-1');
    final dead = await ours('xveil-rt-4243');
    final asked = <int>[];

    final removed = await sweepStaleRuntimeDirs(
      base.path,
      selfPid: 1,
      pidAlive: (p) async {
        asked.add(p);
        return p == 4242;
      },
    );

    expect(removed, 1);
    expect(live.existsSync(), isTrue);
    expect(dead.existsSync(), isFalse);
    expect(
      asked,
      containsAll([4242, 4243]),
      reason: 'the pid out of a collision name has to be the one asked about',
    );
  });

  test('unknown liveness retains the directories despite calendar metadata',
      () async {
    final silent = await ours('xveil-rt-5001');
    final busy = await ours('xveil-rt-5002-4');
    final asked = <int>[];
    Future<bool?> cannotTell(int p) async {
      asked.add(p);
      return null;
    }

    final reference = DateTime.now();
    for (final interval in [
      const Duration(minutes: 2),
      const Duration(hours: 1),
      const Duration(days: 1),
      const Duration(days: 365),
      const Duration(days: 3650),
    ]) {
      for (final direction in [-1, 1]) {
        await File('${silent.path}/app.sock').setLastModified(
          reference.add(interval * direction),
        );
        expect(
          await sweepStaleRuntimeDirs(
            base.path,
            selfPid: 1,
            pidAlive: cannotTell,
          ),
          0,
        );
        expect(silent.existsSync(), isTrue);
        expect(busy.existsSync(), isTrue);
      }
    }
    expect(asked, containsAll([5001, 5002]));
  });

  test('a changed process observation preserves the runtime directory', () async {
    final dir = await ours('xveil-rt-5001');
    var checks = 0;
    expect(
      await sweepStaleRuntimeDirs(
        base.path,
        selfPid: 1,
        pidAlive: (_) async => checks++ == 0 ? false : null,
      ),
      0,
    );
    expect(dir.existsSync(), isTrue);
  });

  test('an unanswerable pid still cannot get a directory that is not ours '
      'deleted', () async {
    // The recency fallback is an extra hurdle, never a replacement for the
    // ownership marker: it decides how long we wait, not whose directory it
    // is. An ancient, untouched `xveil-rt-<pid>` planted by anything else in a
    // shared base stays exactly where it is.
    final impostor = Directory('${base.path}/xveil-rt-6001');
    await impostor.create();
    await File('${impostor.path}/somebody-elses-data').writeAsString('old');

    final removed = await sweepStaleRuntimeDirs(
      base.path,
      selfPid: 1,
      pidAlive: (_) async => null,
    );

    expect(removed, 0);
    expect(impostor.existsSync(), isTrue);
  });

  test('the running process is recognized through the OS', () async {
    expect(await defaultPidAlive(pid), isTrue);
    expect(await defaultPidAlive(0x7FFFFFFF), isFalse);
    expect(await defaultPidAlive(0), isNull);
  });

  test('a name that only looks like one of ours is not one of ours', () async {
    // Everything here carries the marker, so the marker cannot be what saves
    // them — the name is.
    final nonNumeric = await ours('xveil-rt-abc');
    final trailing = await ours('xveil-rt-4321-');
    final nested = await ours('xveil-rt-4321-1-2');
    final prefixed = await ours('not-xveil-rt-4321');

    expect(await sweep(), 0);
    expect(nonNumeric.existsSync(), isTrue);
    expect(trailing.existsSync(), isTrue);
    expect(nested.existsSync(), isTrue);
    expect(prefixed.existsSync(), isTrue);
  });

  test('native working directories without owner evidence are retained', () async {
    final dir = Directory('${base.path}/veil-deferred-abc');
    await dir.create();
    final file = await File('${dir.path}/outbox.db').writeAsString('fixture');
    await file.setLastModified(DateTime.now().subtract(const Duration(days: 3650)));
    expect(await sweep(), 0);
    expect(dir.existsSync(), isTrue);
  });

  test('an unreadable base is not an error', () async {
    expect(
      await sweepStaleRuntimeDirs(
        '${base.path}/never-created',
        selfPid: 1,
        singleInstanceHost: true,
      ),
      0,
    );
  });
}
