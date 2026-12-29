// The direct download route serves attachments, not the store.
//
// report24 A4-1: `GET /v1/files/download` took any `fileId` and read it out of
// the file store — where `groups.index` and `group:<hex>` carry epoch keys in
// `kk`/`ckk`, and `cloud.capabilities.registry.v2` carries provider seeds. A
// read-only token, whose whole purpose is reading messages, could name them.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/api/attachment_downloads.dart';
import 'package:xveil/data/storage/storage.dart';

const _attachment =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _unreferenced =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

class _Store implements Storage, AttachmentReadFence {
  int revision = 0, session = 0;
  @override
  bool Function() captureAttachmentSession() {
    final original = session;
    return () => original == session;
  }

  bool complete = true, fail = false;
  Completer<void>? blocked;

  @override
  bool Function() captureAttachmentReadFence() {
    final seen = revision;
    return () => revision == seen;
  }

  _Store(this.referenced);

  Set<String> referenced;
  int snapshots = 0;
  final Map<String, Uint8List> files = {
    _attachment: Uint8List.fromList([1, 2, 3]),
    _unreferenced: Uint8List.fromList([4, 5, 6]),
    'groups.index': Uint8List.fromList([7, 7, 7]),
    'cloud.capabilities.registry.v2': Uint8List.fromList([8, 8, 8]),
  };

  @override
  Future<SharedContentReferenceSnapshot>
  sharedContentReferenceSnapshot() async {
    snapshots++;
    await blocked?.future;
    if (fail) throw StateError("offline");
    return SharedContentReferenceSnapshot(
      storedContentIds: files.keys.toSet(),
      referencedContentIds: referenced,
      complete: complete,
    );
  }

  @override
  Future<int?> fileSize(String fileId) async => files[fileId]?.length;

  @override
  Future<Uint8List?> readFileRange(String id, int offset, int length) async {
    final bytes = files[id];
    if (bytes == null) return null;
    final end = offset + length;
    return Uint8List.sublistView(
      bytes,
      offset,
      end > bytes.length ? bytes.length : end,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('expired grants cannot survive failed or partial inventory', () async {
    var now = 0;
    final store = _Store({_attachment});
    final downloads = AttachmentDownloads(store, elapsedMs: () => now);
    expect(await downloads.mayServe(_attachment), isTrue);
    now = 31000;
    store.fail = true;
    expect(await downloads.mayServe(_attachment), isFalse);
    store.fail = false;
    store.complete = false;
    now += 6000;
    expect(await downloads.mayServe(_attachment), isFalse);
    store.complete = true;
    now += 6000;
    expect(await downloads.mayServe(_attachment), isTrue);
  });

  test('overlapping scans share work and discard a revoked result', () async {
    final store = _Store({_attachment})..blocked = Completer<void>();
    final downloads = AttachmentDownloads(store);
    final readers = List.generate(12, (_) => downloads.mayServe(_attachment));
    store.revision++;
    store.blocked!.complete();
    expect(await Future.wait(readers), everyElement(isFalse));
    expect(store.snapshots, 1);
  });

  test('revocation invalidates a warm cache and an open stream', () async {
    final store = _Store({_attachment});
    final downloads = AttachmentDownloads(store);
    final source = await downloads.open(_attachment);
    store.referenced = {};
    store.revision++;
    expect(await source!.read(0, 3), isNull);
    expect(await downloads.open(_attachment), isNull);
  });

  test(
    'recheck a changed inventory without switching an open stream',
    () async {
      final store = _Store({_attachment, _unreferenced});
      final downloads = AttachmentDownloads(store);
      final source = await downloads.open(_attachment);
      store.referenced = {_attachment};
      store.revision++;
      expect(await source!.read(0, 3), [1, 2, 3]);
      expect(store.snapshots, 2);
      store.session++;
      store.revision++;
      expect(await source.read(0, 3), isNull);
    },
  );

  test('a profile switch during a range read discards its bytes', () async {
    final store = _Store({_attachment});
    var active = true;
    final downloads = AttachmentDownloads(store, current: () => active);
    final source = await downloads.open(_attachment);
    final read = source!.read(0, 3);
    active = false;
    expect(await read, isNull);
    expect(await downloads.open(_attachment), isNull);
  });

  test('an attachment a message references is served', () async {
    final store = _Store({_attachment});
    final downloads = AttachmentDownloads(store);

    final source = await downloads.open(_attachment);
    expect(source, isNotNull);
    expect(source!.size, 3);
  });

  test('internal key material is not', () async {
    final store = _Store({_attachment});
    final downloads = AttachmentDownloads(store);

    // The exact ids the finding names: group epoch keys and the capability
    // registry with its provider seeds.
    expect(await downloads.open('groups.index'), isNull);
    expect(await downloads.open('cloud.capabilities.registry.v2'), isNull);
  });

  test('a stored blob nothing references is not served either', () async {
    // The point of asking for PROVENANCE rather than filtering names: an id
    // nobody wrote a denylist entry for is still refused.
    final store = _Store({_attachment});
    expect(await AttachmentDownloads(store).open(_unreferenced), isNull);
  });

  test(
    'an attachment that arrives after the walk becomes downloadable',
    () async {
      var clock = 1000;
      final store = _Store({_attachment});
      final downloads = AttachmentDownloads(store, elapsedMs: () => clock);

      expect(await downloads.open(_unreferenced), isNull);
      store.referenced = {_attachment, _unreferenced};

      // Within the refresh floor the answer is still the cached one…
      clock += 1000;
      expect(await downloads.open(_unreferenced), isNull);

      // …and past it, one walk picks the new attachment up.
      clock += 6000;
      expect(await downloads.open(_unreferenced), isNotNull);
    },
  );

  test(
    'normal attachment inventory refresh has an elapsed upper bound',
    () async {
      var tick = 0;
      final store = _Store({_attachment});
      final downloads = AttachmentDownloads(store, elapsedMs: () => tick);
      expect(await downloads.open(_attachment), isNotNull);
      expect(store.snapshots, 1);
      // The normal local reference inventory changes after the first read.
      store.referenced = {_unreferenced};
      tick = 30001;
      expect(await downloads.open(_unreferenced), isNotNull);
      expect(store.snapshots, 2);
      expect(await downloads.open(_attachment), isNull);
    },
  );

  test(
    'a caller asking for ids that do not exist cannot drive a scan each time',
    () async {
      var clock = 1000;
      final store = _Store({_attachment});
      final downloads = AttachmentDownloads(store, elapsedMs: () => clock);

      for (var i = 0; i < 20; i++) {
        expect(await downloads.open('c' * 64), isNull);
        clock += 100; // 2 seconds of hammering, under the floor
      }

      expect(
        store.snapshots,
        lessThanOrEqualTo(2),
        reason: 'the message log must not be walked once per request',
      );
    },
  );
}
