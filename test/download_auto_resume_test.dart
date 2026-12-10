import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/boot_session_clock_native.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/core/error_journal.dart';
import 'package:xveil/data/serve_source.dart'
    show
        NewPlainDownload,
        VeilPlainFileSink,
        plainDownloadDestinationIdentity,
        veilPlainFileSinkOpener;
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/kv_log_store.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/content_manifest.dart';
import 'package:xveil/state/messaging.dart';

import 'support/clock_stand_cases.dart';

NodeId _id(int s) => NodeId(Uint8List.fromList(List.filled(32, s)));

Uint8List _rnd(int n, int seed) {
  final r = Random(seed);
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

/// In-memory byte channel (one direction of a pipe): writes append, reads drain
/// (await on empty), EOF when the writer closes.
class _Chan {
  final _buf = BytesBuilder(copy: false);
  int _len = 0;
  bool _closed = false;
  Completer<void>? _waiter;

  void add(Uint8List d) {
    _buf.add(d);
    _len += d.length;
    _wake();
  }

  void close() {
    _closed = true;
    _wake();
  }

  void _wake() {
    final w = _waiter;
    _waiter = null;
    w?.complete();
  }

  Future<Uint8List> take(int maxBytes) async {
    while (_len == 0 && !_closed) {
      await (_waiter = Completer<void>()).future;
    }
    if (_len == 0 && _closed) return Uint8List(0); // EOF
    final all = _buf.takeBytes();
    _len = 0;
    if (all.length <= maxBytes) return all;
    _buf.add(Uint8List.sublistView(all, maxBytes)); // carry the remainder
    _len = all.length - maxBytes;
    return Uint8List.sublistView(all, 0, maxBytes);
  }
}

class _PipeEnd implements ReliableStream {
  _PipeEnd(this._w, this._r, {this.onWrite, this.onAbort});
  final _Chan _w; // I write here (peer reads)
  final _Chan _r; // I read here
  final void Function()? onWrite;
  final void Function()? onAbort;
  @override
  Future<void> write(Uint8List data) async {
    onWrite?.call();
    _w.add(data);
  }
  @override
  Future<Uint8List> read({int maxBytes = 65536}) => _r.take(maxBytes);
  @override
  Future<void> close() async => _w.close();
  @override
  Future<void> abort() async {
    onAbort?.call();
    _w.close();
  }
}

/// Datagram + reliable-stream loopback link between two peers. Setting [peer]
/// to null models a dead network (datagrams vanish, stream opens fail) — the
/// "interrupted download" condition the auto-resume driver must recover from.
class _StreamLink implements VeilTransport, StreamTransport {
  _StreamLink(this._me);
  final NodeId _me;
  final _in = StreamController<InboundMessage>.broadcast();
  final sessionCounts = StreamController<int>.broadcast();
  _StreamLink? peer;
  NodeId? sourceDevice;
  bool streamOpensFail = false;
  bool dropPieceChunks = false;
  final _accepts =
      <({ReliableStream stream, NodeId src, SenderProvenance provenance})>[];
  Completer<void>? _acceptWaiter;

  @override
  Future<NodeId> nodeId() async => _me;
  @override
  Stream<InboundMessage> messages() => _in.stream;

  /// Frames sent per destination — lets a test count how often a resume tick
  /// actually reached out, which is the thing parking is supposed to stop.
  final sendsTo = <String, int>{};
  void Function(NodeId dst, Uint8List payload)? observeSend;
  Future<void>? Function(Uint8List)? beforeSend;

  @override
  Future<void> send(
    NodeId dst,
    Uint8List payload, {
    bool anonymous = false,
  }) async {
    sendsTo[dst.hex] = (sendsTo[dst.hex] ?? 0) + 1;
    observeSend?.call(dst, payload);
    if (dropPieceChunks &&
        WireEnvelope.decode(payload).kind == WireKind.pieceChunk) {
      return;
    }
    final before = beforeSend?.call(payload);
    if (before != null) await before;
    peer?._in.add(
      InboundMessage(
        src: _me,
        srcDevice: sourceDevice,
        payload: payload,
        provenance: SenderProvenance.sessionPeer,
      ),
    );
  }

  @override
  Future<void> sendWithReply(NodeId dst, Uint8List payload) =>
      send(dst, payload);
  @override
  Future<void> sendReply(int replyId, Uint8List payload) async {}
  @override
  Stream<int> sessionCount() async* {
    yield 1;
    yield* sessionCounts.stream;
  }
  @override
  Future<List<PeerInfo>> peers() async => const [];
  @override
  Future<void> dispose() async {
    await sessionCounts.close();
    await _in.close();
  }

  @override
  Future<void> warmStreamPeer(NodeId dst) async => warmedPeers.add(dst.hex);
  final warmedPeers = <String>[];

  /// Stream opens per destination — lets a test say WHO was contacted.
  final openStreamAttempts = <String, int>{};
  void Function()? onStreamOpen;
  void Function(int openNumber)? onStreamWrite;
  void Function(int openNumber)? onStreamAbort;
  Future<void>? Function()? beforeStreamOpen;

  @override
  Future<ReliableStream?> openStream(NodeId dst) async {
    final openNumber = (openStreamAttempts[dst.hex] ?? 0) + 1;
    openStreamAttempts[dst.hex] = openNumber;
    onStreamOpen?.call();
    final before = beforeStreamOpen?.call();
    if (before != null) await before;
    if (streamOpensFail) return null;
    final p = peer;
    if (p == null) return null;
    final aToB = _Chan(), bToA = _Chan();
    p._accepts.add((
      stream: _PipeEnd(bToA, aToB),
      src: _me,
      // The anonymous lane is claimed BY CONSTRUCTION in production (the
      // initiator comes off an onion cell), so the fake says exactly that.
      provenance: SenderProvenance.claimed,
    ));
    final w = p._acceptWaiter;
    p._acceptWaiter = null;
    w?.complete();
    return _PipeEnd(
      aToB,
      bToA,
      onWrite: () => onStreamWrite?.call(openNumber),
      onAbort: () => onStreamAbort?.call(openNumber),
    );
  }

  @override
  Future<({ReliableStream stream, NodeId src, SenderProvenance provenance})?>
  acceptStream({Duration timeout = const Duration(seconds: 2)}) async {
    if (_accepts.isEmpty) {
      try {
        await (_acceptWaiter = Completer<void>()).future.timeout(timeout);
      } catch (_) {
        return null; // timed out
      }
    }
    return _accepts.isEmpty ? null : _accepts.removeAt(0);
  }
}

SpaceOpener _mem() {
  final s = FakeKvLogStore();
  return ({required password, required bool create}) => s;
}

MessagingService _makeService(
  _StreamLink t,
  HiddenVolumeStorage s, {
  Duration? streamPayloadIdleTimeout,
  int? streamRangeParallelism,
  DateTime Function()? now,
  DateTime Function()? retryNow,
  Future<BootSessionClock?> Function()? downloadBootClock,
}) => MessagingService(
  t,
  s,
  now: now,
  retryNow: retryNow,
  downloadBootClock: downloadBootClock,
  contentPacing: Duration.zero,
  plainFileStream: true,
  streamPullMaxAttempts: 2,
  streamPayloadIdleTimeout: streamPayloadIdleTimeout,
  streamRangeParallelism: streamRangeParallelism,
);

class _HeldFileLookupStorage extends HiddenVolumeStorage {
  _HeldFileLookupStorage(super.opener);
  final entered = Completer<void>();
  final release = Completer<void>();
  String? heldContentId;

  @override
  Future<bool> hasFile(String fileId) async {
    if (fileId == heldContentId && !entered.isCompleted) {
      entered.complete();
      await release.future;
    }
    return super.hasFile(fileId);
  }
}

class _ObservedResumeStorage extends HiddenVolumeStorage {
  _ObservedResumeStorage(super.opener);
  void Function(Uint8List)? onRegistryWrite;
  Future<void> Function()? beforeRegistryWrite;
  Future<void> Function(NodeId)? afterContactLookup;
  void Function()? onForbiddenRead;
  void Function(int)? beforeFilePiece;
  String? refuseSavedPathFor;
  String? refuseGoneReadFor;
  bool refuseNextRegistryRead = false;
  int registryReads = 0;

  @override
  Future<Contact?> getContact(NodeId nodeId) async {
    final contact = await super.getContact(nodeId);
    final hook = afterContactLookup;
    if (hook != null) await hook(nodeId);
    return contact;
  }

  @override
  Future<String?> getSetting(String key) async {
    if (refuseGoneReadFor != null && key == 'gone:$refuseGoneReadFor') {
      refuseGoneReadFor = null;
      throw const FileSystemException('Fixture availability read failed');
    }
    return super.getSetting(key);
  }

  @override
  Future<void> putSetting(String key, String value) async {
    if (refuseSavedPathFor != null && key == 'saved:$refuseSavedPathFor') {
      throw const FileSystemException('Cannot record the saved path');
    }
    await super.putSetting(key, value);
  }

  @override
  Future<Uint8List?> loadFile(String id, {int? maxBytes}) async {
    if (id == 'download-resume.registry.v1') {
      registryReads++;
      if (refuseNextRegistryRead) {
        refuseNextRegistryRead = false;
        throw const FileSystemException(
          'Container temporarily unavailable',
          null,
          OSError('Input/output error', 5),
        );
      }
    }
    return super.loadFile(id, maxBytes: maxBytes);
  }

  @override
  Future<void> storeFile(
    String id,
    Uint8List bytes, {
    String? name,
    List<String> retireHints = const [],
  }) async {
    if (id == 'download-resume.registry.v1') await beforeRegistryWrite?.call();
    await super.storeFile(id, bytes, name: name, retireHints: retireHints);
    if (id == 'download-resume.registry.v1') onRegistryWrite?.call(bytes);
  }

  @override
  Future<void> storeFilePiece(
    String fileId,
    int pieceIndex,
    int pieceCount,
    int pieceSize,
    int totalSize,
    Uint8List bytes, {
    String? name,
  }) async {
    beforeFilePiece?.call(pieceIndex);
    await super.storeFilePiece(
      fileId,
      pieceIndex,
      pieceCount,
      pieceSize,
      totalSize,
      bytes,
      name: name,
    );
  }

  @override
  Future<bool> hasFile(String id) async {
    final forbidden = onForbiddenRead;
    if (forbidden != null) {
      forbidden();
      throw StateError('container already closed');
    }
    return super.hasFile(id);
  }
}

void _shrinkResumeDelays(MessagingService m) {
  m.downloadResumeStartDelay = const Duration(milliseconds: 200);
  m.downloadResumeBackoffBase = const Duration(milliseconds: 200);
  m.downloadResumeLiveGrace = const Duration(milliseconds: 500);
}

Future<void> _waitOffer(HiddenVolumeStorage s, NodeId from, String cid) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (DateTime.now().isBefore(deadline)) {
    for (final m in await s.loadMessages(from.hex)) {
      if (m.fileContentId == cid) return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  fail('offer for $cid never surfaced');
}

void main() {
  late NodeId a, b;
  late _StreamLink tA, tB;
  late HiddenVolumeStorage sA, sB;
  late MessagingService mA, mB;

  setUp(() async {
    a = _id(1);
    b = _id(2);
    tA = _StreamLink(a);
    tB = _StreamLink(b);
    tA.peer = tB;
    tB.peer = tA;
    sA = HiddenVolumeStorage(_mem());
    sB = HiddenVolumeStorage(_mem());
    await sA.open(password: 'a', createIfMissing: true);
    await sB.open(password: 'b', createIfMissing: true);
    mA = _makeService(tA, sA)..start();
    mB = _makeService(tB, sB)..start();
    await sA.upsertContact(Contact(nodeId: b, status: ContactStatus.accepted));
    await sB.upsertContact(Contact(nodeId: a, status: ContactStatus.accepted));
  });
  tearDown(() async {
    await mA.dispose();
    await mB.dispose();
    await tA.dispose();
    await tB.dispose();
  });

  /// A advertises [data]; B (policy "always ask") ends up with a stored offer.
  Future<String> offerToB(Uint8List data, String name) async {
    await mB.setFileDownloadPolicy(
      mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
    );
    final cid = await mA.sendFileStreaming(
      b,
      name,
      data.length,
      (o, l) async => Uint8List.sublistView(data, o, o + l),
      close: () async {},
    );
    expect(cid, isNotNull);
    await _waitOffer(sB, a, cid!);
    return cid;
  }

  void cutLink() {
    tA.peer = null;
    tB.peer = null;
  }

  void healLink() {
    tA.peer = tB;
    tB.peer = tA;
  }

  test(
    'optional download side tasks may fail while the primary file arrives',
    () async {
      await mB.dispose();
      final storage = _ObservedResumeStorage(_mem());
      await storage.open(password: 'b', createIfMissing: true);
      sB = storage;
      mB = _makeService(tB, sB)..start();
      await sB.upsertContact(
        Contact(nodeId: a, status: ContactStatus.accepted),
      );
      final bytes = _rnd(4096, 120);
      final cid = await offerToB(bytes, 'side-task-refusal.bin');
      await pumpEventQueue();
      errorJournal.clear();
      addTearDown(errorJournal.clear);
      var calls = 0;
      mB.deviceContentPull = (_) async {
        calls++;
        throw StateError('fixture optional device read refused');
      };
      storage.refuseGoneReadFor = cid;
      final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      await received.timeout(const Duration(seconds: 10));
      expect(await sB.loadFile(cid), bytes);
      expect(calls, 1);
      expect(storage.refuseGoneReadFor, isNull);
      expect(
        errorJournal.entries.map((e) => e.kind),
        containsAll(['device-content-pull', 'download-availability-clear']),
      );
    },
  );

  for (final (manifestStored, damaged, onDiskWithoutOffer) in [
    (true, false, false),
    (false, false, false),
    (true, true, false),
    (false, true, false),
    (false, false, true),
  ]) {
    test('restart recovers a complete pending container download '
        '(manifest: $manifestStored, damaged: $damaged, '
        'on disk without offer: $onDiskWithoutOffer)', () async {
      const name = 'container-recovery.bin';
      final bytes = _rnd(400000, 567);
      final manifest = ContentManifest.fromBytes(
        name,
        bytes,
        pieceSize: onDiskWithoutOffer
            ? 192 * 1024
            : ContentManifest.defaultPieceSize,
      );
      final cid = onDiskWithoutOffer
          ? manifest.contentId
          : await offerToB(bytes, name);
      expect(manifest.contentId, cid);
      cutLink();
      await mB.downloadContent(a, cid);
      expect(await mB.pendingAutoResumeContentIds(), [cid]);
      await mB.dispose();

      if (onDiskWithoutOffer) {
        final dir = await Directory.systemTemp.createTemp('xveil-recover-blob');
        addTearDown(() => dir.delete(recursive: true));
        sB.useOnDiskTier(dir, minBytes: 0);
      }
      if (damaged || onDiskWithoutOffer) {
        for (var index = 0; index < manifest.pieceCount; index++) {
          final offset = index * manifest.pieceSize;
          final piece = bytes.sublist(
            offset,
            offset + manifest.pieceLength(index),
          );
          if (damaged && index == 1) piece[0] ^= 0xff;
          await sB.storeFilePiece(
            cid,
            index,
            manifest.pieceCount,
            manifest.pieceSize,
            bytes.length,
            piece,
            name: name,
          );
        }
      } else {
        await sB.storeFile(cid, bytes, name: name);
      }
      if (damaged) healLink();
      if (manifestStored) {
        await sB.storeFile(
          'mf:$cid',
          utf8.encode(jsonEncode(manifest.toJson())),
        );
      } else {
        await sB.deleteStoredFile('mf:$cid');
      }
      expect(await sB.hasFile(cid), isTrue);
      tB.openStreamAttempts.clear();
      tB.sendsTo.clear();
      mB = _makeService(tB, sB)
        ..downloadResumeStartDelay = onDiskWithoutOffer
            ? const Duration(hours: 1)
            : Duration.zero;
      final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      received.ignore();
      mB.start();
      if (onDiskWithoutOffer) {
        expect(await mB.pendingAutoResumeContentIds(), [cid]);
        expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      }

      expect((await received.timeout(const Duration(seconds: 5))).name, name);
      expect(await sB.loadFile(cid), bytes);
      expect(await sB.hasFile('mf:$cid'), isTrue);
      if (damaged) {
        expect(tB.openStreamAttempts, isNotEmpty);
      } else {
        expect(tB.openStreamAttempts, isEmpty);
        expect(tB.sendsTo, isEmpty);
      }
      if (onDiskWithoutOffer) {
        expect(await sB.loadMessages(a.hex), isEmpty);
      }
      await mB.dispose();
      mB = _makeService(tB, sB);
      expect(await mB.pendingAutoResumeContentIds(), isEmpty);
    });
  }

  for (final restart in [false, true]) {
    test('download at zero can use datagrams after stream failure '
        '(restart: $restart)', () async {
      final bytes = _rnd(48000, 805);
      final cid = await offerToB(bytes, 'resume-at-zero.bin');
      final other = _id(3);
      if (restart) {
        await sB.upsertContact(
          Contact(nodeId: other, status: ContactStatus.accepted),
        );
      }
      cutLink();
      expect(
        await mB.downloadContentFromAny([if (restart) other, a], cid),
        ContentDownloadResult.noOffer,
      );
      expect(await sB.fileSize(cid), isNull);
      expect(await mB.pendingAutoResumeContentIds(), [cid]);
      if (restart) {
        await mB.dispose();
        final stored = await sB.loadFile('mf:$cid');
        expect(stored, isNotNull);
        final manifest = ContentManifest.fromJson(
          jsonDecode(utf8.decode(stored!)) as Map<String, dynamic>,
        );
        expect(manifest?.contentId, cid);
        mB = _makeService(tB, sB)..downloadResumeStartDelay = Duration.zero;
      }

      tB.streamOpensFail = true;
      healLink();
      final probes = Map<String, int>.of(tB.openStreamAttempts);
      final requested = <WireKind>[];
      final pieceRequestTargets = <NodeId>[];
      tB.observeSend = (dst, payload) {
        final envelope = WireEnvelope.decode(payload);
        requested.add(envelope.kind);
        if (envelope.kind == WireKind.pieceRequest) {
          pieceRequestTargets.add(dst);
        }
      };
      final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      if (restart) {
        mB.start();
      } else {
        await mB.reconcileOnConnect();
      }
      await received.timeout(const Duration(seconds: 6));
      expect(await sB.loadFile(cid), bytes);
      expect(requested, contains(WireKind.pieceRequest));
      if (restart) expect(requested, isNot(contains(WireKind.contentReoffer)));
      expect(pieceRequestTargets, everyElement(a));
      expect(tB.openStreamAttempts[a.hex], greaterThan(probes[a.hex] ?? 0));
      await mB.dispose();
      mB = _makeService(tB, sB);
      expect(await mB.pendingAutoResumeContentIds(), isEmpty);
    });
  }

  for (final savedLayout in ['missing', 'current', 'stale', 'cancelled']) {
    test('datagram repair after restart (manifest: $savedLayout)', () async {
      const name = 'datagram-repair.bin';
      final bytes = _rnd(270000, 773);
      final cid = await offerToB(bytes, name);
      final manifest = ContentManifest.fromBytes(
        name,
        bytes,
        chunkBytes: savedLayout == 'current'
            ? 4096
            : ContentManifest.defaultChunkBytes,
      );
      cutLink();
      await mB.downloadContent(a, cid);
      expect(await mB.pendingAutoResumeContentIds(), [cid]);
      await mB.dispose();

      for (var index = 0; index < manifest.pieceCount; index++) {
        final offset = index * manifest.pieceSize;
        final piece = bytes.sublist(
          offset,
          offset + manifest.pieceLength(index),
        );
        if (index == 0) piece[0] ^= 0xff;
        await sB.storeFilePiece(
          cid,
          index,
          manifest.pieceCount,
          manifest.pieceSize,
          bytes.length,
          piece,
          name: name,
        );
      }
      if (savedLayout == 'current' || savedLayout == 'stale') {
        await sB.storeFile(
          'mf:$cid',
          utf8.encode(jsonEncode(manifest.toJson())),
        );
      } else {
        await sB.deleteStoredFile('mf:$cid');
      }
      expect(await sB.hasFile(cid), isTrue);
      healLink();
      tB.streamOpensFail = true;
      final reoffers = <WireEnvelope>[];
      final requests = <List<int>?>[];
      final sendingOffer = Completer<void>();
      final releaseOffer = Completer<void>();
      final handledOffer = Completer<void>();
      var lateAcks = 0;
      if (savedLayout == 'cancelled') {
        tA.beforeSend = (payload) {
          if (WireEnvelope.decode(payload).kind != WireKind.contentManifest) {
            return null;
          }
          if (!sendingOffer.isCompleted) sendingOffer.complete();
          return releaseOffer.future;
        };
        addTearDown(() {
          if (!releaseOffer.isCompleted) releaseOffer.complete();
        });
      }
      tB.beforeSend = (payload) {
        final e = WireEnvelope.decode(payload);
        if (e.kind == WireKind.ack &&
            releaseOffer.isCompleted &&
            ++lateAcks == 2) {
          handledOffer.complete();
        }
        if (e.kind == WireKind.contentReoffer) reoffers.add(e);
        if (e.kind == WireKind.pieceRequest) {
          final request = parsePieceRequest(e.body);
          requests.add(request.indices ?? request.bitmaps?.keys.toList());
        }
        return null;
      };
      mB = _makeService(tB, sB)..downloadResumeStartDelay = Duration.zero;
      final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      received.ignore();
      mB.start();

      if (savedLayout == 'cancelled') {
        await sendingOffer.future.timeout(const Duration(seconds: 5));
        try {
          await mB.cancelContentDownload(cid);
        } finally {
          releaseOffer.complete();
        }
        await handledOffer.future.timeout(const Duration(seconds: 5));
        expect(requests, isEmpty);
        expect(await mB.pendingAutoResumeContentIds(), isEmpty);
        final damaged = Uint8List.fromList(bytes)..[0] ^= 0xff;
        expect(await sB.loadFile(cid), damaged);
        expect(await sB.hasFile('mf:$cid'), isFalse);
        return;
      }
      await received.timeout(const Duration(seconds: 5));
      expect(await sB.loadFile(cid), bytes);
      expect(reoffers, hasLength(savedLayout == 'current' ? 0 : 1));
      expect(
        requests.length,
        greaterThanOrEqualTo(savedLayout == 'stale' ? 2 : 1),
      );
      expect(requests, everyElement(equals([0])));
      await mB.dispose();
      mB = _makeService(tB, sB);
      expect(await mB.pendingAutoResumeContentIds(), isEmpty);
    });
  }

  for (final (streamAlreadyOpen, damagedCopy) in [
    (false, false),
    (true, false),
    (true, true),
  ]) {
    test(
      'plaintext download survives an unusable local copy '
      '(stream already open: $streamAlreadyOpen, damaged copy: $damagedCopy)',
      () async {
        await mB.dispose();
        await sB.close();
        final storage = _HeldFileLookupStorage(_mem());
        await storage.open(password: 'b', createIfMissing: true);
        await storage.upsertContact(
          Contact(nodeId: a, status: ContactStatus.accepted),
        );
        sB = storage;
        mB = _makeService(tB, sB)..start();

        final bytes = _rnd(100000, 263);
        const name = 'local-copy-unavailable.bin';
        final cid = await offerToB(bytes, name);
        if (streamAlreadyOpen) {
          tB.onStreamOpen = () => storage.heldContentId = cid;
        } else {
          storage.heldContentId = cid;
        }
        addTearDown(() {
          if (!storage.release.isCompleted) storage.release.complete();
        });

        final received = mB.contentReceived.firstWhere(
          (event) => event.contentId == cid,
        );
        final actual = Uint8List(bytes.length);
        var closed = 0;
        const path = '/virtual/local-copy-unavailable.bin';
        final started = mB.downloadContentToFile(
          a,
          cid,
          path,
          write: (offset, data) async =>
              actual.setRange(offset, offset + data.length, data),
          close: () async => closed++,
        );
        final lookup = expectLater(
          started,
          completion(ContentDownloadResult.started),
        );
        await storage.entered.future.timeout(const Duration(seconds: 5));
        expect(tB.openStreamAttempts[a.hex] ?? 0, streamAlreadyOpen ? 1 : 0);
        if (damagedCopy) {
          final manifest = ContentManifest.fromBytes(name, bytes);
          await storage.storeFile(cid, Uint8List.fromList(bytes)..[0] ^= 0xff);
          await storage.storeFile(
            'mf:$cid',
            utf8.encode(jsonEncode(manifest.toJson())),
          );
          storage.release.complete();
        } else {
          storage.release.completeError(
            const FileSystemException('Cannot look up the local copy'),
          );
        }

        await lookup;
        expect(
          (await received.timeout(const Duration(seconds: 5))).savedToPath,
          path,
        );
        expect(actual, bytes);
        expect(closed, 1);
        expect(await mB.contentSavedPath(cid), path);
        expect(tB.openStreamAttempts[a.hex], 1);
      },
    );
  }

  test(
    'cold download queue retries a transient registry read refusal',
    () async {
      await mB.dispose();
      await sB.close();
      final observed = _ObservedResumeStorage(_mem());
      await observed.open(password: 'b', createIfMissing: true);
      await observed.upsertContact(
        Contact(nodeId: a, status: ContactStatus.accepted),
      );
      sB = observed;
      mB = _makeService(tB, sB)..start();
      try {
        final bytes = _rnd(24 * 1024, 17);
        final cid = await offerToB(bytes, 'read-recovery.bin');
        cutLink();
        await mB.downloadContent(a, cid);
        expect(await mB.pendingAutoResumeContentIds(), contains(cid));
        await mB.dispose();

        // The reopened service has no previous offline→online event. The only
        // failed read happens before it can discover the saved request.
        healLink();
        final before = observed.registryReads;
        observed.refuseNextRegistryRead = true;
        mB = _makeService(tB, sB)
          ..downloadResumeStartDelay = Duration.zero
          ..downloadResumeBackoffBase = const Duration(milliseconds: 10);
        final completed = mB.contentReceived.firstWhere(
          (e) => e.contentId == cid,
        );
        mB.start();
        await completed.timeout(const Duration(seconds: 5));

        expect(observed.registryReads, before + 2);
        expect(await sB.loadFile(cid), orderedEquals(bytes));
      } finally {
        await mB.dispose();
        await observed.close();
      }
    },
  );

  test(
    'cancel during resume preparation cannot recreate durable intent',
    () async {
      await mB.dispose();
      final gated = _HeldFileLookupStorage(_mem());
      await gated.open(password: 'b', createIfMissing: true);
      sB = gated;
      mB = _makeService(tB, sB)..start();
      final cid = _id(73).hex;
      gated.heldContentId = cid;
      final preparing = mB.downloadContentToFileFromAny(
        const [],
        cid,
        'cancelled.bin',
        write: (_, _) async {},
        close: () async {},
        userInitiated: false,
      );
      await gated.entered.future;
      try {
        await mB.cancelContentDownload(cid);
      } finally {
        gated.release.complete();
      }
      await preparing;
      expect(await mB.pendingAutoResumeContentIds(), isNot(contains(cid)));
      await mB.dispose();
      mB = _makeService(tB, sB)..start();
      expect(await mB.pendingAutoResumeContentIds(), isNot(contains(cid)));
      await mB.downloadContentToFileFromAny(
        const [],
        cid,
        'new-request.bin',
        write: (_, _) async {},
        close: () async {},
      );
      await Future<void>.delayed(Duration.zero);
      expect(await mB.pendingAutoResumeContentIds(), contains(cid));
    },
  );

  for (final action in [
    'cancel',
    'cancel and replace',
    'replace',
    'clear',
    'dispose',
  ]) {
    test(
      'a delayed resume opener cannot revive its destination after $action',
      () async {
        await mB.dispose();
        final observed = _ObservedResumeStorage(_mem());
        await observed.open(password: 'b', createIfMissing: true);
        await observed.upsertContact(
          Contact(nodeId: a, status: ContactStatus.accepted),
        );
        sB = observed;
        mB = _makeService(tB, sB)..start();
        final cid = await offerToB(_rnd(4096, 85), 'late-destination.bin');
        cutLink();
        const oldPath = '/virtual/old-destination.bin';
        const newPath = '/virtual/new-destination.bin';
        await mB.downloadContentToFile(
          a,
          cid,
          oldPath,
          write: (_, _) async {},
          close: () async {},
        );
        await mB.dispose();
        final entered = Completer<void>();
        final opened = Completer<VeilPlainFileSink?>();
        var closes = 0;
        var writes = 0;
        final settled = Completer<String>();
        void settle(String outcome) {
          if (!settled.isCompleted) settled.complete(outcome);
        }

        mB = _makeService(tB, sB)
          ..downloadResumeStartDelay = Duration.zero
          ..plainFileSinkOpener = (_, {bool resume = false}) {
            entered.complete();
            return opened.future;
          };
        mB.start();
        await entered.future.timeout(const Duration(seconds: 10));
        if (action.startsWith('cancel')) await mB.cancelContentDownload(cid);
        if (action.contains('replace')) {
          await mB.downloadContentToFile(
            a,
            cid,
            newPath,
            write: (_, _) async {},
            close: () async {},
          );
        }
        if (action == 'clear') await mB.clearPendingDownloads();
        if (action == 'dispose') {
          await mB.dispose();
          observed.onForbiddenRead = () => settle('read after shutdown');
        }
        observed.onRegistryWrite = (bytes) {
          final entries = jsonDecode(utf8.decode(bytes)) as List;
          if (entries.any((e) => e['path'] == oldPath)) {
            settle('old path revived');
          }
        };
        opened.complete((
          write: (_, _) async {
            writes++;
          },
          close: () async {
            closes++;
            settle('closed');
          },
          read: null,
        ));
        try {
          expect(
            await settled.future.timeout(const Duration(seconds: 10)),
            'closed',
          );
          expect(closes, 1);
          expect(writes, 0);
        } finally {
          observed.onRegistryWrite = null;
          observed.onForbiddenRead = null;
        }
        await mB.dispose();
        mB = _makeService(tB, sB);
        final pending = await mB.pendingAutoResumeContentIds();
        if (action.contains('replace')) {
          expect(pending, contains(cid));
          final registry =
              jsonDecode(
                    utf8.decode(
                      (await sB.loadFile('download-resume.registry.v1'))!,
                    ),
                  )
                  as List;
          expect(registry.single['path'], newPath);
        } else if (action == 'dispose') {
          expect(
            pending,
            contains(cid),
            reason: 'shutdown preserves the request',
          );
        } else {
          expect(pending, isNot(contains(cid)));
        }
      },
      timeout: const Timeout(Duration(minutes: 1)),
    );
  }

  for (final oldResult in ['sink', 'null', 'exception']) {
    test(
      'a late $oldResult opener cannot release a replacement resume slot',
      () async {
        await mB.dispose();
        final observed = _ObservedResumeStorage(_mem());
        await observed.open(password: 'b', createIfMissing: true);
        await observed.upsertContact(
          Contact(nodeId: a, status: ContactStatus.accepted),
        );
        sB = observed;
        cutLink();
        const oldPath = '/virtual/slot-old.bin';
        const newPath = '/virtual/slot-new.bin';
        const name = 'replacement-slot.bin';
        final bytes = _rnd(4096, 86);
        final cid = ContentManifest.fromBytes(name, bytes).contentId;
        mB = _makeService(tB, sB);
        expect(
          await mB.downloadContentToFileFromAny(
            const [],
            cid,
            oldPath,
            write: (_, _) async {},
            close: () async {},
          ),
          ContentDownloadResult.noOffer,
        );
        final oldEntered = Completer<void>();
        final newEntered = Completer<void>();
        final oldOpen = Completer<VeilPlainFileSink?>();
        final newOpen = Completer<VeilPlainFileSink?>();
        var opens = 0;
        mB.downloadResumeStartDelay = Duration.zero;
        mB.plainFileSinkOpener = (_, {bool resume = false}) {
          opens++;
          if (opens == 1) {
            oldEntered.complete();
            return oldOpen.future;
          }
          expect(opens, 2);
          newEntered.complete();
          return newOpen.future;
        };
        mB.start();
        healLink();
        expect(await offerToB(bytes, name), cid);
        await oldEntered.future.timeout(const Duration(seconds: 10));
        await mB.cancelContentDownload(cid);
        await observed.upsertContact(
          Contact(nodeId: a, status: ContactStatus.blocked),
        );
        expect(
          await mB.downloadContentToFileFromAny(
            const [],
            cid,
            newPath,
            write: (_, _) async {},
            close: () async {},
          ),
          ContentDownloadResult.noOffer,
        );
        await observed.upsertContact(
          Contact(nodeId: a, status: ContactStatus.accepted),
        );
        expect(await offerToB(bytes, name), cid);
        await newEntered.future.timeout(const Duration(seconds: 10));
        // The authorization can change while the current file opener waits.
        // The new attempt must still hand off its intent and close its sink once.
        await observed.upsertContact(
          Contact(nodeId: a, status: ContactStatus.blocked),
        );
        var replacementWrites = 0;
        observed.onRegistryWrite = (bytes) {
          final entries = jsonDecode(utf8.decode(bytes)) as List;
          if (entries.any((e) => e['path'] == newPath)) replacementWrites++;
        };
        var oldCloses = 0;
        if (oldResult == 'sink') {
          oldOpen.complete((
            write: (_, _) async => fail('retired sink received bytes'),
            close: () async {
              oldCloses++;
            },
            read: null,
          ));
        } else if (oldResult == 'null') {
          oldOpen.complete(null);
        } else {
          oldOpen.completeError(StateError('late retired opener failure'));
        }
        // Drain the old continuation and its finally before releasing the new
        // opener. No network-speed threshold determines this interleaving.
        await Future<void>.delayed(Duration.zero);
        final newClosed = Completer<void>();
        var newCloses = 0;
        newOpen.complete((
          write: (_, _) async {},
          close: () async {
            newCloses++;
            if (!newClosed.isCompleted) newClosed.complete();
          },
          read: null,
        ));
        await newClosed.future.timeout(const Duration(seconds: 10));
        await Future<void>.delayed(Duration.zero);
        observed.onRegistryWrite = null;
        expect(
          replacementWrites,
          1,
          reason:
              'the current attempt must still hand off, not just close as stale',
        );
        expect(oldCloses, oldResult == 'sink' ? 1 : 0);
        expect(newCloses, 1);
        expect(
          (await mB.contentResumeState.first)[cid],
          ContentResumeState.paused,
        );
        expect(opens, 2);
      },
      timeout: const Timeout(Duration(minutes: 1)),
    );
  }

  for (final throwsOnOpen in [false, true]) {
    test('temporary destination ${throwsOnOpen ? 'exception' : 'refusal'} '
        'preserves resume intent and verified bytes across restart', () async {
      final data = _rnd(700000, 83);
      final cid = await offerToB(data, 'destination-recovery.bin');
      final dir = await Directory.systemTemp.createTemp('xveil-sink-recovery-');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/download.bin';
      // One verified 256-KiB piece survived an earlier interrupted run.
      const pieceSize = 256 * 1024;
      await File(path).writeAsBytes(data.sublist(0, pieceSize), flush: true);
      cutLink();
      await mB.downloadContentToFile(
        a,
        cid,
        path,
        write: (_, _) async {},
        close: () async {},
      );
      expect(await mB.pendingAutoResumeContentIds(), contains(cid));
      await mB.dispose();

      final refused = Completer<void>();
      mB = _makeService(tB, sB)
        ..downloadResumeStartDelay = Duration.zero
        ..plainFileSinkOpener = (path, {bool resume = false}) async {
          expect(resume, isTrue);
          refused.complete();
          if (throwsOnOpen) {
            throw StateError('temporary destination unavailable');
          }
          return null;
        };
      mB.start();
      await refused.future.timeout(const Duration(seconds: 10));
      // Settle the continuation after the opener, then dispose drains the
      // durable write chain. No network-duration threshold is under test.
      await Future<void>.delayed(Duration.zero);
      await mB.dispose();
      mB = _makeService(tB, sB);
      expect(
        await mB.pendingAutoResumeContentIds(),
        contains(cid),
        reason: 'failure to open a destination is neither success nor cancel',
      );
      expect(await File(path).readAsBytes(), data.sublist(0, pieceSize));

      healLink();
      _shrinkResumeDelays(mB);
      final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      mB.start();
      final event = await received.timeout(const Duration(seconds: 20));
      expect(event.savedToPath, path);
      expect(await File(path).readAsBytes(), data);
      await mB.dispose();
      mB = _makeService(tB, sB);
      expect(await mB.pendingAutoResumeContentIds(), isNot(contains(cid)));
    }, timeout: const Timeout(Duration(minutes: 1)));
  }

  test('an inaccessible destination parks after bounded retries and still '
      'supports explicit cancellation', () async {
    final data = _rnd(4096, 84);
    final cid = await offerToB(data, 'unavailable-destination.bin');
    cutLink();
    await mB.downloadContentToFile(
      a,
      cid,
      '/virtual/unavailable.bin',
      write: (_, _) async {},
      close: () async {},
    );
    await mB.dispose();
    var attempts = 0;
    final eightAttempts = Completer<void>();
    mB = _makeService(tB, sB)
      ..downloadResumeStartDelay = Duration.zero
      ..downloadResumeBackoffBase = const Duration(milliseconds: 1)
      ..downloadResumeBackoffCap = const Duration(milliseconds: 1)
      ..plainFileSinkOpener = (path, {bool resume = false}) async {
        attempts++;
        if (attempts == 8) eightAttempts.complete();
        return null;
      };
    mB.start();
    await eightAttempts.future.timeout(const Duration(seconds: 10));
    // Many complete retry periods: a parked destination must stay idle.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(attempts, 8);
    expect(await mB.pendingAutoResumeContentIds(), contains(cid));
    mB.onDirectSessionUp(a);
    await pumpEventQueue();
    expect((await mB.contentResumeState.first)[cid], ContentResumeState.paused);
    await mB.cancelContentDownload(cid);
    await mB.dispose();
    mB = _makeService(tB, sB);
    expect(await mB.pendingAutoResumeContentIds(), isNot(contains(cid)));
  });

  test(
    'manual resume reuses a paused plaintext destination and its verified pieces',
    () async {
      const pieceSize = ContentManifest.defaultPieceSize;
      final data = _rnd(pieceSize + 4096, 287);
      final cid = await offerToB(data, 'paused-attachment.bin');
      final dir = await Directory.systemTemp.createTemp('xveil-manual-resume');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/completed.bin';
      final initial = (await veilPlainFileSinkOpener(path))!;
      addTearDown(initial.close);
      await initial.write(0, Uint8List.sublistView(data, 0, pieceSize));
      final identity = plainDownloadDestinationIdentity(path)!;
      cutLink();
      await mB.downloadContentToFile(
        a,
        cid,
        path,
        write: initial.write,
        close: initial.close,
      );
      await mB.dispose();

      var writable = false;
      final writes = <int>[];
      final reopened = <String>[];
      healLink();
      tB.streamOpensFail = true;
      mB = _makeService(tB, sB)
        ..downloadResumeStartDelay = Duration.zero
        ..downloadResumeLiveGrace = Duration.zero
        ..downloadResumeBackoffBase = const Duration(milliseconds: 1)
        ..downloadResumeBackoffCap = const Duration(milliseconds: 1)
        ..plainFileSinkOpener = (target, {bool resume = false}) async {
          reopened.add(target);
          if (!writable) return null;
          final sink = (await veilPlainFileSinkOpener(
            target,
            resume: resume,
            expectedIdentity: identity,
          ))!;
          return (
            read: sink.read,
            close: sink.close,
            write: (offset, bytes) async {
              writes.add(offset);
              await sink.write(offset, bytes);
            },
          );
        };
      final paused = mB.contentResumeState.firstWhere(
        (states) => states[cid] == ContentResumeState.paused,
      );
      paused.ignore();
      mB.start();
      await paused.timeout(const Duration(seconds: 5));
      expect(await File(path).readAsBytes(), data.sublist(0, pieceSize));
      final opensBeforeResume = reopened.length;

      writable = true;
      final completed = mB.contentReceived.firstWhere(
        (e) => e.contentId == cid,
      );
      completed.ignore();
      mB.resumePausedContentDownload(cid);
      mB.resumePausedContentDownload(cid);
      expect(
        (await completed.timeout(const Duration(seconds: 8))).savedToPath,
        path,
      );
      expect(reopened.skip(opensBeforeResume), [path]);
      expect(plainDownloadDestinationIdentity(path), identity);
      expect(writes, [pieceSize]);
      expect(await File(path).readAsBytes(), data);
    },
  );

  test('encrypted download interrupted by shutdown auto-resumes on the next '
      'service start (durable pending registry)', () async {
    final data = _rnd(500000, 11);
    final cid = await offerToB(data, 'movie.bin');

    // Network dies, the user taps download anyway: the attempt cannot
    // complete, but the durable intent must be recorded.
    cutLink();
    await mB.downloadContent(a, cid);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(await mB.pendingAutoResumeContentIds(), contains(cid));

    // App shutdown mid-intent.
    await mB.dispose();

    // Relaunch on the same storage with the network back: no user action.
    healLink();
    final mB2 = _makeService(tB, sB);
    _shrinkResumeDelays(mB2);
    final got = mB2.contentReceived.first;
    final restored = mB2.contentResumeState.firstWhere(
      (s) => s.containsKey(cid),
    );
    mB2.start();
    try {
      expect(
        (await restored.timeout(const Duration(seconds: 5)))[cid],
        ContentResumeState.retrying,
      );
      final ev = await got.timeout(const Duration(seconds: 20));
      expect(ev.contentId, cid);
      expect(await sB.loadFile(cid), data);
      // The registry record is consumed by the completion.
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(await mB2.pendingAutoResumeContentIds(), isNot(contains(cid)));
    } finally {
      await mB2.dispose();
      mB = _makeService(tB, sB); // give tearDown something to dispose
    }
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('failed swarm download retries with backoff in-session and completes '
      'once the network heals', () async {
    final data = _rnd(300000, 13);
    final cid = await offerToB(data, 'doc.bin');
    _shrinkResumeDelays(mB);

    cutLink();
    final got = mB.contentReceived.first;
    final r = await mB.downloadContentFromAny([a], cid);
    expect(r, ContentDownloadResult.noOffer);

    healLink();
    final ev = await got.timeout(const Duration(seconds: 20));
    expect(ev.contentId, cid);
    expect(await sB.loadFile(cid), data);
  }, timeout: const Timeout(Duration(minutes: 1)));

  for (final plaintext in [false, true]) {
    test('a completed ${plaintext ? 'plaintext' : 'stored'} download survives '
        'a slow and failed receipt', () async {
      final data = _rnd(400000, 61);
      final cid = await offerToB(data, 'receipt-after-file.bin');
      await pumpEventQueue();
      final ackId = (await sB.loadMessages(a.hex))
          .singleWhere((message) => message.fileContentId == cid)
          .id;

      final entered = Completer<void>();
      final release = Completer<void>();
      tB.beforeSend = (payload) {
        WireEnvelope? envelope;
        try {
          envelope = WireEnvelope.decode(payload);
        } catch (_) {
          return null;
        }
        if (envelope.kind != WireKind.ack ||
            (envelope.id != ackId && envelope.id != cid)) {
          return null;
        }
        if (!entered.isCompleted) entered.complete();
        return release.future.then((_) => throw StateError('receipt failed'));
      };
      final dir = await Directory.systemTemp.createTemp('xveil-file-receipt-');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/received.bin';
      final out = plaintext
          ? await File(path).open(mode: FileMode.write)
          : null;
      final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      var failures = 0;
      final sub = mB.contentDownloadFailed
          .where((id) => id == cid)
          .listen((_) => failures++);
      addTearDown(sub.cancel);
      final download = out == null
          ? mB.downloadContentFromAny([a], cid)
          : mB.downloadContentToFileFromAny(
              [a],
              cid,
              path,
              write: (offset, bytes) async {
                await out.setPosition(offset);
                await out.writeFrom(bytes);
              },
              close: () async {
                await out.close();
              },
            );
      try {
        await entered.future.timeout(const Duration(seconds: 3));
        expect(
          (await received.timeout(const Duration(seconds: 1))).savedToPath,
          out == null ? null : path,
        );
        expect(await download, ContentDownloadResult.started);
        expect(release.isCompleted, isFalse);
        expect(
          out == null ? await sB.loadFile(cid) : await File(path).readAsBytes(),
          data,
        );
        expect(await mA.sendText(b, 'parallel chat receipt'), isTrue);
        await pumpEventQueue();
        final chat = (await sA.loadMessages(b.hex)).singleWhere(
          (m) => m.body == 'parallel chat receipt',
        );
        expect(chat.status, MessageStatus.delivered);
        release.complete();
        await pumpEventQueue();
        expect(failures, 0);
        expect(await mB.pendingAutoResumeContentIds(), isNot(contains(cid)));
      } finally {
        if (!release.isCompleted) release.complete();
        await download;
      }
    });
  }

  for (final wake in [
    'direct route',
    'fresh offer',
    'route during pull',
    'overlay recovery',
    'overlay recovery during pull',
    'live holder message',
  ]) {
    test('$wake advances a download waiting for backoff', () async {
      final data = _rnd(400000, 113);
      const name = 'recover-during-backoff.bin';
      final holderDevice = _id(7);
      if (wake == 'direct route' || wake == 'live holder message') {
        tA.sourceDevice = holderDevice;
      }
      final cid = await offerToB(data, name);
      mB
        ..downloadResumeLiveGrace = Duration.zero
        ..downloadResumeBackoffBase = const Duration(minutes: 2)
        ..downloadResumeBackoffCap = const Duration(minutes: 2);
      cutLink();
      if (wake.startsWith('overlay recovery')) tB.sessionCounts.add(0);
      final entered = Completer<void>();
      final release = Completer<void>();
      final duringPull = wake.endsWith('during pull');
      if (duringPull) {
        tB.beforeStreamOpen = () {
          if (entered.isCompleted) return null;
          entered.complete();
          return release.future;
        };
        addTearDown(() {
          if (!release.isCompleted) release.complete();
        });
      }
      final first = mB.downloadContentFromAny([a], cid);
      if (duringPull) {
        await entered.future.timeout(const Duration(seconds: 2));
        if (wake == 'route during pull') {
          mB.onDirectSessionUp(a);
        } else {
          tB.sessionCounts.add(1);
        }
        await pumpEventQueue();
        release.complete();
      }
      expect(await first, ContentDownloadResult.noOffer);
      expect(await mB.pendingAutoResumeContentIds(), contains(cid));
      expect(mB.autoResumeTicks, 0);
      final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      healLink();
      if (wake == 'direct route') {
        mB.routeFor = (id) => id == a ? _id(8) : null;
        mB.onDirectSessionUp(a);
        await Future<void>.delayed(const Duration(milliseconds: 2200));
        expect(mB.autoResumeTicks, 0, reason: 'another device holds the bytes');
        mB.routeFor = (id) => id == a ? holderDevice : null;
        for (var i = 0; i < 10; i++) {
          mB.onDirectSessionUp(a);
        }
      }
      if (wake == 'fresh offer') expect(await offerToB(data, name), cid);
      if (wake == 'overlay recovery') {
        tB.sessionCounts
          ..add(1)
          ..add(2);
      }
      if (wake == 'live holder message') {
        // A sync beacon and a message from another device of the same
        // identity may arrive while the actual holder is still unreachable.
        tB.sessionCounts.add(2);
        await tA.send(b, const WireEnvelope.sync('{}').encode());
        tA.sourceDevice = _id(8);
        expect(await mA.sendText(b, 'Another device is online'), isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 2200));
        expect(mB.autoResumeTicks, 0);

        tA.sourceDevice = holderDevice;
        expect(await mA.sendText(b, 'The file holder is back'), isTrue);
      }
      await received.timeout(const Duration(seconds: 7));
      expect(await sB.loadFile(cid), data);
      expect(mB.autoResumeTicks, 1);
    });
  }

  for (final seconds in clockStandOffsets) {
    test('clock stand: ordinary file transfer with receiver offset '
        '${seconds}s', () async {
      final origin = DateTime.now();
      final elapsed = Stopwatch()..start();
      DateTime retryNow() => origin.add(elapsed.elapsed);
      await mB.dispose();
      mB = _makeService(
        tB,
        sB,
        now: () => retryNow().add(Duration(seconds: seconds)),
        retryNow: retryNow,
      )..start();
      final bytes = _rnd(400000, 113);
      final cid = await offerToB(bytes, 'clock-stand.bin');
      final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(
        await mB.downloadContentFromAny([a], cid),
        ContentDownloadResult.started,
      );
      await received.timeout(const Duration(seconds: 7));
      expect(await sB.loadFile(cid), bytes);
    });

    test('clock stand: download recovery after wall clock correction '
        'from ${seconds}s', () async {
      const backoff = Duration(minutes: 2);
      final backoffArmed = Completer<void>();
      var wallOffset = Duration(seconds: seconds);
      final origin = DateTime.now();
      final elapsed = Stopwatch()..start();
      DateTime retryNow() => origin.add(elapsed.elapsed);
      await runZoned(
        () async {
          await mB.dispose();
          mB = _makeService(
            tB,
            sB,
            now: () => retryNow().add(wallOffset),
            retryNow: retryNow,
          )
            ..downloadResumeLiveGrace = Duration.zero
            ..downloadResumeBackoffBase = backoff
            ..downloadResumeBackoffCap = backoff
            ..start();
          final bytes = _rnd(400000, 113);
          final cid = await offerToB(bytes, 'recover-after-clock-correction.bin');
          cutLink();
          tB.sessionCounts.add(0);
          expect(
            await mB.downloadContentFromAny([a], cid),
            ContentDownloadResult.noOffer,
          );
          await backoffArmed.future.timeout(const Duration(seconds: 2));
          expect(await mB.pendingAutoResumeContentIds(), contains(cid));
          expect(mB.autoResumeTicks, 0);

          final received = mB.contentReceived.firstWhere(
            (e) => e.contentId == cid,
          );
          wallOffset = Duration.zero;
          healLink();
          tB.sessionCounts.add(1);
          await received.timeout(const Duration(seconds: 7));
          expect(await sB.loadFile(cid), bytes);
          expect(mB.autoResumeTicks, 1);
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (_, parent, zone, delay, callback) {
            if (delay == backoff && !backoffArmed.isCompleted) {
              backoffArmed.complete();
            }
            return parent.createTimer(zone, delay, callback);
          },
        ),
      );
    });
  }

  for (final cancelFirst in [false, true]) {
    test('an old stream open cannot send after a new download starts '
        '(explicit cancellation: $cancelFirst)', () async {
      final bytes = _rnd(4096, 121);
      final cid = await offerToB(bytes, 'replace-pending-stream-open.bin');
      final oldStarted = Completer<void>(), newStarted = Completer<void>();
      final oldGate = Completer<void>(), newGate = Completer<void>();
        final oldAborted = Completer<void>();
      var opens = 0;
      final writes = <int>[];
      tB.beforeStreamOpen = () {
        switch (++opens) {
          case 1:
            oldStarted.complete();
            return oldGate.future;
          case 2:
            newStarted.complete();
            return newGate.future;
          default:
            return null;
        }
      };
      tB.onStreamWrite = writes.add;
        tB.onStreamAbort = (openNumber) {
          if (openNumber == 1 && !oldAborted.isCompleted) oldAborted.complete();
        };
      addTearDown(() {
        if (!oldGate.isCompleted) oldGate.complete();
        if (!newGate.isCompleted) newGate.complete();
      });

      final old = mB.downloadContent(a, cid);
      await oldStarted.future.timeout(const Duration(seconds: 3));
      if (cancelFirst) await mB.cancelContentDownload(cid);
      final replacement = mB.downloadContent(a, cid);
      await newStarted.future.timeout(const Duration(seconds: 3));
      oldGate.complete();
      expect(await old, ContentDownloadResult.noOffer);
        await oldAborted.future.timeout(const Duration(seconds: 3));
      await pumpEventQueue();
      expect(writes, isEmpty, reason: 'the replacement has not opened yet');
      expect(await sB.hasFile(cid), isFalse);

      final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      newGate.complete();
      expect(await replacement, ContentDownloadResult.started);
      await received.timeout(const Duration(seconds: 5));
      expect(await sB.loadFile(cid), bytes);
      expect(writes, isNotEmpty);
      expect(writes, everyElement(2));
    });
  }

  for (final cancelFirst in [false, true]) {
    test('a retired range download cannot start a sequential fallback '
        '(explicit cancellation: $cancelFirst)', () async {
      await mB.dispose();
      final storage = _HeldFileLookupStorage(_mem());
      await storage.open(password: 'b', createIfMissing: true);
      sB = storage;
      mB = MessagingService(
        tB,
        sB,
        contentPacing: Duration.zero,
        streamRangeEnabled: true,
        streamRangeParallelism: 1,
        streamPullMaxAttempts: 1,
      )..start();
      await sB.upsertContact(
        Contact(nodeId: a, status: ContactStatus.accepted),
      );
      final bytes = _rnd(ContentManifest.defaultPieceSize * 2 + 1, 123);
      final cid = await offerToB(bytes, 'replace-range-fallback.bin');
      tB.streamOpensFail = true;
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      // The range workers have exhausted their opens when the background job
      // next checks whether another receiver finished storing this content.
      storage.heldContentId = cid;
      addTearDown(() {
        if (!storage.release.isCompleted) storage.release.complete();
      });
      await storage.entered.future.timeout(const Duration(seconds: 10));

      final replacementOpened = Completer<void>();
      final releaseReplacement = Completer<void>();
      addTearDown(() {
        if (!releaseReplacement.isCompleted) releaseReplacement.complete();
      });
      tB.streamOpensFail = false;
      tB.beforeStreamOpen = () {
        if (replacementOpened.isCompleted) return null;
        replacementOpened.complete();
        return releaseReplacement.future;
      };
      if (cancelFirst) await mB.cancelContentDownload(cid);
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      await replacementOpened.future.timeout(const Duration(seconds: 3));
      final opens = tB.openStreamAttempts[a.hex];
      storage.release.complete();
      await pumpEventQueue();
      expect(tB.openStreamAttempts[a.hex], opens);
      expect(await sB.hasFile(cid), isFalse);

      final received = mB.contentReceived.firstWhere(
        (event) => event.contentId == cid,
      );
      releaseReplacement.complete();
      await received.timeout(const Duration(seconds: 5));
      expect(await sB.loadFile(cid), bytes);
    });
  }

  for (final (plaintext, holderReturned) in [
    (false, true),
    (true, true),
    (false, false),
  ]) {
    test(
      '${plaintext ? 'file' : 'stored'} download checks a holder wake during source selection '
      '(holder returned: $holderReturned)',
      () async {
        await mB.dispose();
        final storage = _ObservedResumeStorage(_mem());
        await storage.open(password: 'b', createIfMissing: true);
        sB = storage;
        mB = _makeService(tB, sB)..start();
        const accepted = ContactStatus.accepted;
        await sB.upsertContact(Contact(nodeId: a, status: accepted));
        final data = _rnd(400000, 118);
        final cid = await offerToB(data, 'recover-during-source-check.bin');
        await sB.upsertContact(
          Contact(nodeId: a, status: ContactStatus.blocked),
        );
        cutLink();
        if (!holderReturned) {
          tB.sessionCounts.add(0);
          await pumpEventQueue();
        }

        final entered = Completer<void>();
        final release = Completer<void>();
        addTearDown(() {
          if (!release.isCompleted) release.complete();
        });
        storage.afterContactLookup = (peer) async {
          if (peer != a || entered.isCompleted) return;
          entered.complete();
          await release.future;
        };
        final directory = Directory.systemTemp.createTempSync(
          'xveil-source-wake-',
        );
        addTearDown(() => directory.deleteSync(recursive: true));
        final file = File('${directory.path}/download.bin');
        final receiver = plaintext ? file.openSync(mode: FileMode.write) : null;
        final arrived = mB.contentReceived.firstWhere((event)=>event.contentId==cid);
        arrived.ignore();
        final first = receiver == null
            ? mB.downloadContentFromAny([a], cid)
            : mB.downloadContentToFileFromAny(
                [a],
                cid,
                file.path,
                write: (offset, bytes) async {
                  receiver.setPositionSync(offset);
                  receiver.writeFromSync(bytes);
                },
                close: () async => receiver.closeSync(),
              );
        await entered.future.timeout(const Duration(seconds: 2));
        healLink();
        if (holderReturned) {
          await sB.upsertContact(Contact(nodeId: a, status: accepted));
          mB.onDirectSessionUp(a);
        } else {
          tB.sessionCounts.add(1);
        }
        await pumpEventQueue();
        release.complete();

        final result=await first;
        expect(result,holderReturned?ContentDownloadResult.started:ContentDownloadResult.noOffer);
        final state = (await mB.contentResumeState.first)[cid];
        if (!holderReturned) {
          expect(state, ContentResumeState.paused);
          expect(tB.openStreamAttempts[a.hex] ?? 0, 0);
          return;
        }
        final received=await arrived.timeout(const Duration(seconds:6));
        expect(received.savedToPath, plaintext ? file.path : null);
        expect(
          plaintext ? await file.readAsBytes() : await sB.loadFile(cid),
          data,
        );
        expect(mB.autoResumeTicks,0);
      },
    );
  }

  test('a recovered holder can retry after the last offline failure', () async {
    await mB.dispose();
    mB = _makeService(
      tB,
      sB,
      streamPayloadIdleTimeout: const Duration(milliseconds: 180),
    )..start();
    final data = _rnd(4096, 117);
    final cid = await offerToB(data, 'recover-at-pause.bin');
    mB
      ..downloadResumeLiveGrace = Duration.zero
      ..downloadResumeBackoffBase = const Duration(milliseconds: 10)
      ..downloadResumeBackoffCap = const Duration(milliseconds: 10);
    cutLink();
    final lastOpen = Completer<void>();
    final release = Completer<void>();
    tB.beforeStreamOpen = () {
      if (mB.autoResumeTicks != 7 || lastOpen.isCompleted) return null;
      lastOpen.complete();
      return release.future;
    };
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    final lastFailure = mB.contentDownloadFailed
        .where((id) => id == cid)
        .skip(7)
        .first;
    expect(
      await mB.downloadContentFromAny([a], cid),
      ContentDownloadResult.noOffer,
    );
    await lastOpen.future.timeout(const Duration(seconds: 5));
    // The existing open still fails, but a fresh direct route was reported
    // before it returned. There will be no second route-up event.
    mB
      ..downloadResumeBackoffBase = const Duration(minutes: 2)
      ..downloadResumeBackoffCap = const Duration(minutes: 2);
    mB.onDirectSessionUp(a);
    await pumpEventQueue();
    release.complete();
    await lastFailure.timeout(const Duration(seconds: 5));
    final received = Completer<void>();
    final receivedSub = mB.contentReceived
        .where((event) => event.contentId == cid)
        .take(1)
        .listen((_) => received.complete());
    addTearDown(receivedSub.cancel);
    healLink();
    await pumpEventQueue();
    expect(
      (await mB.contentResumeState.first)[cid],
      ContentResumeState.retrying,
    );
    await received.future.timeout(const Duration(seconds: 5));
    expect(await sB.loadFile(cid), data);
    expect(mB.autoResumeTicks, 8);
  });

  for (final answersReoffers in [false, true]) {
    test(
      'zero-byte retries stay paused '
      '${answersReoffers ? 'even when the holder reoffers' : 'while offline'}',
      () async {
        await mB.dispose();
        mB = _makeService(
          tB,
          sB,
          streamPayloadIdleTimeout: const Duration(milliseconds: 180),
        )..start();
        final bytes = _rnd(4096, 14);
        final cid = await offerToB(bytes, 'no-progress.bin');
        mB
          ..downloadResumeLiveGrace = Duration.zero
          ..downloadResumeBackoffBase = const Duration(milliseconds: 10)
          ..downloadResumeBackoffCap = const Duration(milliseconds: 10);
        if (answersReoffers) {
          tB.streamOpensFail = true;
          tA.dropPieceChunks = true;
        } else {
          cutLink();
        }
        final senderFrames = tA.sendsTo[b.hex] ?? 0;
        final states = <ContentResumeState?>[];
        final resumeSub = mB.contentResumeState.listen(
          (s) => states.add(s[cid]),
        );
        addTearDown(resumeSub.cancel);
        var failures = 0;
        final exhausted = Completer<void>();
        final failureSub = mB.contentDownloadFailed
            .where((id) => id == cid)
            .listen((_) {
              if (++failures == 8) exhausted.complete();
            });
        addTearDown(failureSub.cancel);

        expect(
          await mB.downloadContentFromAny([a], cid),
          ContentDownloadResult.noOffer,
        );
        await exhausted.future.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 100));

        expect(failures, 8);
        expect(mB.autoResumeTicks, 7);
        expect(await mB.pendingAutoResumeContentIds(), contains(cid));
        expect(states, contains(ContentResumeState.paused));
        expect(
          (await mB.contentResumeState.first)[cid],
          ContentResumeState.paused,
        );
        if (answersReoffers) {
          expect(tA.sendsTo[b.hex], greaterThan(senderFrames));
          // A delayed duplicate of the offer supplies no new path for bytes.
          final before = tA.sendsTo[b.hex]!;
          expect(await mB.requestContentReoffer(a, cid), isTrue);
          await Future<void>.delayed(const Duration(milliseconds: 150));
          expect(tA.sendsTo[b.hex], greaterThan(before));
          expect(
            (await mB.contentResumeState.first)[cid],
            ContentResumeState.paused,
          );
          expect(mB.autoResumeTicks, 7);
        }

        final received = mB.contentReceived.firstWhere(
          (e) => e.contentId == cid,
        );
        final resumed = mB.contentResumeState.firstWhere(
          (s) => s[cid] == ContentResumeState.retrying,
        );
        final removed = mB.contentResumeState
            .skip(1)
            .firstWhere((s) => !s.containsKey(cid));
        tB.streamOpensFail = false;
        tA.dropPieceChunks = false;
        healLink();
        if (answersReoffers) {
          mB.onDirectSessionUp(a);
        } else {
          expect(await mA.sendText(b, 'Back online'), isTrue);
        }
        await resumed.timeout(const Duration(seconds: 10));
        await received.timeout(const Duration(seconds: 10));
        await removed.timeout(const Duration(seconds: 10));
        expect(await sB.loadFile(cid), bytes);
      },
    );
  }

  test(
    'rereading an existing piece does not keep a stalled download retrying',
    () async {
      final data = _rnd(700000, 88);
      final cid = await offerToB(data, 'partial.bin');
      final dir = await Directory.systemTemp.createTemp(
        'xveil-resume-partial-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/partial.bin';
      const pieceSize = 256 * 1024;
      final partial = data.sublist(0, pieceSize);
      await File(path).writeAsBytes(partial, flush: true);

      cutLink();
      await mB.downloadContentToFile(
        a,
        cid,
        path,
        write: (_, _) async => fail('the offline transfer wrote a piece'),
        close: () async {},
      );
      expect(await mB.pendingAutoResumeContentIds(), contains(cid));
      await mB.dispose();

      mB =
          MessagingService(
              tB,
              sB,
              contentPacing: Duration.zero,
              plainFileStream: true,
              streamPullMaxAttempts: 2,
              streamPayloadIdleTimeout: const Duration(milliseconds: 150),
            )
            ..downloadResumeStartDelay = Duration.zero
            ..downloadResumeBackoffBase = const Duration(milliseconds: 15)
            ..downloadResumeBackoffCap = const Duration(milliseconds: 15)
            ..downloadResumeLiveGrace = Duration.zero;
      var failures = 0;
      var scans = 0;
      final eightFailures = Completer<void>();
      final failureSub = mB.contentDownloadFailed
          .where((id) => id == cid)
          .listen((_) {
            if (++failures == 8) eightFailures.complete();
          });
      final progressSub = mB.contentProgress
          .where((e) => e.contentId == cid)
          .listen((e) {
            if (e.done == pieceSize) scans++;
          });
      addTearDown(failureSub.cancel);
      addTearDown(progressSub.cancel);
      mB.start();

      await eightFailures.future.timeout(const Duration(seconds: 15));
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(scans, 8);
      expect(failures, 8);
      expect(mB.autoResumeTicks, 8);
      expect(await File(path).readAsBytes(), partial);
      expect(await mB.pendingAutoResumeContentIds(), contains(cid));

      final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      healLink();
      // The same bytes reach the chat as a genuinely new send.
      expect(await offerToB(data, 'partial.bin'), cid);
      expect(
        (await received.timeout(const Duration(seconds: 15))).savedToPath,
        path,
      );
      expect(await File(path).readAsBytes(), data);
    },
    timeout: const Timeout(Duration(minutes: 1)),
  );

  test('a download whose only holder is no longer a source parks, and a '
      'reconnect does not wake it', () async {
    final data = _rnd(4096, 71);
    final cid = await offerToB(data, 'gone.bin');
    _shrinkResumeDelays(mB);

    // Start it while the link is down so a pending record survives.
    cutLink();
    await mB.downloadContentFromAny([a], cid);
    expect(await mB.pendingAutoResumeContentIds(), contains(cid));

    // The holder stops being someone B may pull from — a contact removed,
    // a membership gone. The pending download is now impossible, not slow.
    await sB.upsertContact(Contact(nodeId: a, status: ContactStatus.blocked));
    // The link stays down on purpose: an offer arriving from a holder is a
    // legitimate reason to un-park, and this test is about the OTHER path —
    // a reconnect re-arming a download nothing has changed about.
    tB.sendsTo.clear();

    await mB.reconcileOnConnect();
    await Future<void>.delayed(const Duration(seconds: 3));
    final ticksAfterFirst = mB.autoResumeTicks;

    // A reconnect is not evidence that a holder came back, so it must not
    // re-arm the download. Before this, every reconnect also cleared the
    // backoff, and the pair kept an impossible download cycling for as long
    // as the app ran.
    tB.warmedPeers.clear();
    tB.sessionCounts
      ..add(0)
      ..add(1);
    await mB.reconcileOnConnect();
    await Future<void>.delayed(const Duration(seconds: 3));

    // A re-armed tick is invisible from outside — it sends nothing and
    // opens nothing, it just burns a timer and a log line, forever. The
    // tick count is the only place the difference shows.
    expect(
      mB.autoResumeTicks,
      ticksAfterFirst,
      reason:
          'the second reconnect did not re-drive a parked download: '
          'parking waits for a holder to show up, not for a clock',
    );
    expect(
      await mB.pendingAutoResumeContentIds(),
      contains(cid),
      reason: 'parked, not forgotten — it resumes when a holder shows up',
    );
    expect(tB.warmedPeers, isEmpty, reason: 'a parked download stays idle');
  }, timeout: const Timeout(Duration(minutes: 1)));

  for (final (plaintext, blockedHolder) in [
    (false, false),
    (true, false),
    (false, true),
    (true, true),
  ]) {
    test(
      'a ${plaintext ? 'plaintext' : 'stored'} request with '
      '${blockedHolder ? 'a blocked holder' : 'no candidate'} pauses immediately and recovers',
      () async {
        final bytes = _rnd(400000, 88);
        const name = 'late-offer.bin';
        final cid = ContentManifest.fromBytes(name, bytes).contentId;
        if (blockedHolder) {
          await sB.upsertContact(
            Contact(nodeId: a, status: ContactStatus.blocked),
          );
        }
        final sources = [if (blockedHolder) a];
        final oldFrames = tB.sendsTo[a.hex] ?? 0;
        final dir = Directory.systemTemp.createTempSync('xveil-await-offer-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final file = File('${dir.path}/save.bin');
        final partial = bytes.sublist(0, ContentManifest.defaultPieceSize);
        if (plaintext) file.writeAsBytesSync(partial);
        final closes = Completer<void>();
        final result = plaintext
            ? await mB.downloadContentToFileFromAny(
                sources,
                cid,
                file.path,
                write: (_, _) async => fail('no source can write yet'),
                close: () async => closes.complete(),
              )
            : await mB.downloadContentFromAny(sources, cid);
        expect(result, ContentDownloadResult.noOffer);
        if (plaintext) await closes.future.timeout(const Duration(seconds: 2));
        expect(
          (await mB.contentResumeState.first)[cid],
          ContentResumeState.paused,
        );
        expect(await mB.pendingAutoResumeContentIds(), contains(cid));
        if (plaintext) expect(await file.readAsBytes(), partial);
        expect(tB.sendsTo[a.hex] ?? 0, oldFrames);
        expect(tB.openStreamAttempts[a.hex] ?? 0, 0);

        final received = mB.contentReceived.firstWhere(
          (e) => e.contentId == cid,
        );
        if (blockedHolder) {
          await sB.upsertContact(
            Contact(nodeId: a, status: ContactStatus.accepted),
          );
        }
        expect(await offerToB(bytes, name), cid);
        final event = await received.timeout(const Duration(seconds: 15));
        if (plaintext) {
          expect(event.savedToPath, file.path);
          expect(await file.readAsBytes(), bytes);
        } else {
          expect(await sB.loadFile(cid), bytes);
        }
      },
    );
  }

  test(
    'an empty resume registry entry can discover a saved offer on startup',
    () async {
      final bytes = _rnd(400000, 89);
      const name = 'restored-offer.bin';
      final cid = ContentManifest.fromBytes(name, bytes).contentId;
      expect(
        await mB.downloadContentFromAny(const [], cid),
        ContentDownloadResult.noOffer,
      );
      await mB.dispose();

      // The full manifest is only on the holder. A chat event can be restored
      // before startup, with no live offer or holder id in the resume entry.
      expect(
        await mA.sendFileStreaming(
          b,
          name,
          bytes.length,
          (offset, length) async =>
              Uint8List.sublistView(bytes, offset, offset + length),
          close: () async {},
        ),
        cid,
      );
      await sB.appendMessage(
        Message(
          id: 'restored-offer',
          conversationId: a.hex,
          direction: MessageDirection.incoming,
          body: name,
          timestamp: DateTime.now(),
          fileContentId: cid,
          fileName: name,
          fileSize: bytes.length,
        ),
      );
      mB = _makeService(tB, sB)..downloadResumeStartDelay = Duration.zero;
      final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      mB.start();
      await received.timeout(const Duration(seconds: 15));
      expect(await sB.loadFile(cid), bytes);
    },
  );

  test('clock stand: a future local calendar cannot discard durable download intent', () async {
    final bytes = _rnd(32000, 891);
    final cid = await offerToB(bytes, 'clock-deferred.bin');
    await mB.dispose();
    final original = DateTime.utc(2026, 1, 1);
    var wall = original.add(const Duration(days: 3650));
    final raw = jsonEncode([
      {
        'cid': cid, 'mode': 'store', 'peers': [a.hex],
        'at': original.toIso8601String(),
      },
    ]);
    await sB.storeFile('download-resume.registry.v1', utf8.encode(raw));
    await sB.putSetting('pending_downloads', 'file:v1');
    mB = _makeService(tB, sB, now: () => wall, retryNow: DateTime.now)
      ..downloadResumeStartDelay = Duration.zero;
    final paused = mB.contentResumeState.firstWhere(
      (states) => states[cid] == ContentResumeState.paused,
    );
    mB.start();
    await paused.timeout(const Duration(seconds: 3));
    expect(await mB.pendingAutoResumeContentIds(), contains(cid));
    expect(mB.autoResumeTicks, 0);
    mB.onDirectSessionUp(a);
    await pumpEventQueue();
    expect(mB.autoResumeTicks, 0);
    expect(utf8.decode((await sB.loadFile('download-resume.registry.v1'))!), raw);
    // The restored clock makes the original age eligible again, without
    // clearing the user's destination or needing another request.
    wall = original;
    final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
    await mB.reconcileOnConnect();
    await received.timeout(const Duration(seconds: 8));
    expect(await sB.loadFile(cid), bytes);
  });

  test('clock stand: explicit resume retains the original request date', () async {
    await mB.dispose();
    final original = DateTime.utc(2026, 1, 1);
    final wall = original.add(const Duration(days: 3650));
    final marker = 'a' * 64;
    var uptime = const Duration(hours: 10);
    Future<BootSessionClock?> boot() async =>
        BootSessionClock(marker, () => uptime);
    final cid = _id(98).hex;
    await sB.putSetting('pending_downloads', jsonEncode([
      {
        'cid': cid, 'mode': 'store', 'peers': <String>[],
        'at': original.toIso8601String(),
      },
    ]));
    mB = _makeService(tB, sB, now: () => wall, retryNow: DateTime.now,
        downloadBootClock: boot)
      ..downloadResumeStartDelay = Duration.zero;
    expect(await mB.pendingAutoResumeContentIds(), [cid]);
    expect((await mB.contentResumeState.first)[cid], ContentResumeState.paused);
    mB.resumePausedContentDownload(cid);
    Map<String, dynamic>? saved;
    for (var i = 0; i < 60; i++) {
      final raw = await sB.loadFile('download-resume.registry.v1');
      if (raw != null) {
        final row = (jsonDecode(utf8.decode(raw)) as List).single as Map;
        if (row['retryAt'] != null) {
          saved = Map<String, dynamic>.from(row);
          break;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(saved?['at'], original.toIso8601String());
    expect(saved?['retryAt'], wall.toIso8601String());
    expect(saved?['retryElapsed'], isNotNull);
    await mB.dispose();
    uptime += const Duration(hours: 1);
    mB = _makeService(tB, sB,
        now: () => wall.add(const Duration(days: 3650)),
        retryNow: DateTime.now, downloadBootClock: boot);
    expect(await mB.pendingAutoResumeContentIds(), [cid]);
    expect((await mB.contentResumeState.first)[cid], ContentResumeState.retrying);
  });

  test('clock stand: same-boot resume completes a recent file with a calendar ten years ahead', () async {
    final bytes = _rnd(32000, 892);
    final cid = await offerToB(bytes, 'recent-elapsed-download.bin');
    await mB.dispose();
    final original = DateTime.utc(2026, 1, 1);
    final marker = 'b' * 64;
    var uptime = const Duration(hours: 100);
    final witness = BootElapsedStamp.observe(
      BootSessionClock(marker, () => uptime),
      original.millisecondsSinceEpoch,
    )!;
    await sB.storeFile('download-resume.registry.v1', utf8.encode(jsonEncode([
      {
        'cid': cid, 'mode': 'store', 'peers': [a.hex],
        'at': original.toIso8601String(),
        'retryElapsed': witness.toJson(),
      },
    ])));
    await sB.putSetting('pending_downloads', 'file:v1');
    uptime += const Duration(hours: 1);
    mB = _makeService(tB, sB,
        now: () => original.add(const Duration(days: 3650)),
        retryNow: DateTime.now,
        downloadBootClock: () async => BootSessionClock(marker, () => uptime))
      ..downloadResumeStartDelay = Duration.zero;
    final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
    mB.start();
    await received.timeout(const Duration(seconds: 8));
    expect(await sB.loadFile(cid), bytes);
  });

  test('clock stand: an old request remains paused after a backward calendar correction', () async {
    await mB.dispose();
    final cid = _id(99).hex;
    final original = DateTime.utc(2026, 1, 1);
    final marker = 'c' * 64;
    var uptime = const Duration(hours: 100);
    final witness = BootElapsedStamp.observe(
      BootSessionClock(marker, () => uptime),
      original.millisecondsSinceEpoch,
    )!;
    final raw = jsonEncode([
      {
        'cid': cid, 'mode': 'store', 'peers': <String>[],
        'at': original.toIso8601String(),
        'retryElapsed': witness.toJson(),
      },
    ]);
    await sB.storeFile('download-resume.registry.v1', utf8.encode(raw));
    await sB.putSetting('pending_downloads', 'file:v1');
    uptime += const Duration(days: 15);
    mB = _makeService(tB, sB,
        now: () => original.subtract(const Duration(days: 3650)),
        retryNow: DateTime.now,
        downloadBootClock: () async => BootSessionClock(marker, () => uptime));
    expect(await mB.pendingAutoResumeContentIds(), [cid]);
    expect((await mB.contentResumeState.first)[cid], ContentResumeState.paused);
    expect(utf8.decode((await sB.loadFile('download-resume.registry.v1'))!), raw);
    mB.resumePausedContentDownload(cid);
    final resumed = await mB.contentResumeState.firstWhere(
      (state) => state[cid] == ContentResumeState.retrying,
    ).timeout(const Duration(seconds: 3));
    expect(resumed[cid], ContentResumeState.retrying);
    final row = (jsonDecode(utf8.decode(
      (await sB.loadFile('download-resume.registry.v1'))!,
    )) as List).single as Map<String, dynamic>;
    expect(row['at'], original.toIso8601String());
    final fresh = BootElapsedStamp.parse(row['retryElapsed'])!;
    expect(fresh.age(BootSessionClock(marker, () => uptime),
        DateTime.parse(row['retryAt'] as String).millisecondsSinceEpoch),
        Duration.zero);
  });

  for (final legacy in [true, false]) {
    test('malformed holders do not stop startup downloads in the '
        '${legacy ? 'legacy setting' : 'registry file'}', () async {
      await mB.dispose();
      final byId = <String, Uint8List>{};
      for (var index = 0; index < 2; index++) {
        final bytes = _rnd(400000, 91 + index);
        final cid = await mA.sendFileStreaming(
          b,
          'resume-$index.bin',
          bytes.length,
          (offset, length) async =>
              Uint8List.sublistView(bytes, offset, offset + length),
          close: () async {},
        );
        expect(cid, isNotNull);
        byId[cid!] = bytes;
      }
      final spaced = '${a.hex.substring(0, 32)} ${a.hex.substring(32)}';
      final withoutHolder = _id(98).hex;
      final requestedAt = DateTime.now().toIso8601String();
      final raw = jsonEncode([
        {
          'cid': withoutHolder,
          'mode': 'store',
          'peers': ['invalid'],
          'at': requestedAt,
        },
        for (final (index, cid) in byId.keys.indexed)
          {
            'cid': cid,
            'mode': 'store',
            'peers': index == 0
                ? ['short', 'z' * 64, 42, spaced, a.hex]
                : [a.hex],
            'at': requestedAt,
          },
      ]);
      if (legacy) {
        await sB.putSetting('pending_downloads', raw);
      } else {
        await sB.storeFile('download-resume.registry.v1', utf8.encode(raw));
        await sB.putSetting('pending_downloads', 'file:v1');
      }
      mB = _makeService(tB, sB)..downloadResumeStartDelay = Duration.zero;
      final completed = mB.contentReceived
          .map((e) => e.contentId)
          .where(byId.containsKey)
          .distinct()
          .take(byId.length)
          .toList();
      final paused = mB.contentResumeState.firstWhere(
        (states) => states[withoutHolder] == ContentResumeState.paused,
      );
      mB.start();
      await paused.timeout(const Duration(seconds: 12));
      expect(
        await completed.timeout(const Duration(seconds: 12)),
        unorderedEquals(byId.keys),
      );
      expect(tB.warmedPeers, [a.hex]);
      expect(tB.openStreamAttempts.keys, [a.hex]);
      for (final entry in byId.entries) {
        expect(await sB.loadFile(entry.key), entry.value);
      }
      expect(await mB.pendingAutoResumeContentIds(), contains(withoutHolder));
    });
  }

  test(
    'an offer arriving during the intent write supplies the missing holder',
    () async {
      await mB.dispose();
      final observed = _ObservedResumeStorage(_mem());
      await observed.open(password: 'b', createIfMissing: true);
      await observed.upsertContact(
        Contact(nodeId: a, status: ContactStatus.accepted),
      );
      sB = observed;
      mB = _makeService(tB, sB)..start();
      final bytes = _rnd(400000, 90);
      const name = 'offer-during-save.bin';
      final cid = ContentManifest.fromBytes(name, bytes).contentId;
      final entered = Completer<void>();
      final release = Completer<void>();
      observed.beforeRegistryWrite = () {
        observed.beforeRegistryWrite = null;
        entered.complete();
        return release.future;
      };
      final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      final download = mB.downloadContentFromAny(const [], cid);
      try {
        await entered.future.timeout(const Duration(seconds: 5));
        expect(await offerToB(bytes, name), cid);
      } finally {
        release.complete();
      }
      expect(await download, ContentDownloadResult.started);
      await received.timeout(const Duration(seconds: 15));
      expect(await sB.loadFile(cid), bytes);
    },
  );

  test('auto-resume does not stack a second pull while the original transfer '
      'is still owned (no duplicate sink, pending record survives)', () async {
    final data = _rnd(200000, 23);
    final cid = await offerToB(data, 'park.bin');
    _shrinkResumeDelays(mB);
    var opens = 0;
    mB.plainFileSinkOpener = (path, {bool resume = false}) async {
      opens++;
      return null;
    };

    // Network dies AFTER the offer, then the user asks for a plain-file
    // save: the call keeps ownership of the transfer (a datagram fetch or
    // a reoffer park) while it waits.
    cutLink();
    await mB.downloadContentToFile(
      a,
      cid,
      '/nonexistent/park.bin',
      write: (o, b) async {},
      close: () async {},
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(await mB.pendingAutoResumeContentIds(), contains(cid));

    // Force resume ticks while the original still owns the transfer.
    await mB.reconcileOnConnect();
    await Future<void>.delayed(const Duration(seconds: 4));

    // The driver must NOT have re-driven with its own sink, and must not
    // have dropped the durable record.
    expect(opens, 0);
    expect(await mB.pendingAutoResumeContentIds(), contains(cid));
  }, timeout: const Timeout(Duration(minutes: 1)));

  for (final (size, extraByte) in [
    (32000, false),
    (400000, false),
    (400000, true),
  ]) {
    test('plaintext destination is verified offline after restart '
        '(size=$size, extra byte=$extraByte)', () async {
      final data = _rnd(size, 201);
      final cid = await offerToB(data, 'complete-before-restart.bin');
      final dir = await Directory.systemTemp.createTemp('xveil-offline-resume');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/destination.bin')
        ..createSync(exclusive: true);
      cutLink();
      await mB.downloadContentToFile(
        a,
        cid,
        file.path,
        write: (_, _) async => fail('the source is offline'),
        close: () async {},
      );
      expect(await mB.pendingAutoResumeContentIds(), [cid]);
      await mB.dispose();
      expect(await sB.loadFile('mf:$cid'), isNotNull);
      final initialBytes = extraByte
          ? (Uint8List(size + 1)..setRange(0, size, data))
          : data;
      await file.writeAsBytes(initialBytes);
      if (!extraByte) await sB.putSetting('saved:$cid', file.path);
      tB.openStreamAttempts.clear();
      tB.sendsTo.clear();

      final outcome = Completer<({String? path, bool openedStream})>();
      mB = _makeService(tB, sB)..downloadResumeStartDelay = Duration.zero;
      final received = mB.contentReceived
          .where((event) => event.contentId == cid)
          .listen((event) {
            if (!outcome.isCompleted) {
              outcome.complete((path: event.savedToPath, openedStream: false));
            }
          });
      addTearDown(received.cancel);
      if (extraByte) {
        final failed = mB.contentDownloadFailed.where((id) => id == cid).listen(
          (_) {
            if (!outcome.isCompleted) {
              outcome.complete((path: null, openedStream: false));
            }
          },
        );
        addTearDown(failed.cancel);
      }
      tB.onStreamOpen = () {
        if (!outcome.isCompleted) {
          outcome.complete((path: null, openedStream: true));
        }
      };
      mB.start();
      final expectedPath = extraByte ? null : file.path;
      expect(await outcome.future.timeout(const Duration(seconds: 5)), (
        path: expectedPath,
        openedStream: false,
      ));
      expect(await mB.contentSavedPath(cid), expectedPath);
      expect(await file.readAsBytes(), initialBytes);
      expect(tB.openStreamAttempts, isEmpty);
      expect(tB.sendsTo, isEmpty);

      await mB.dispose();
      mB = _makeService(tB, sB);
      expect(
        await mB.pendingAutoResumeContentIds(),
        extraByte ? [cid] : isEmpty,
      );
    });
  }

  for (final (route, plaintext) in [
    for (final route in ['datagram', 'stream', 'range'])
      for (final plaintext in [false, true]) (route, plaintext),
    ('any-source range', false),
  ]) {
    test('a $route write failure keeps saved bytes and the download request '
        '(plaintext=$plaintext)', () async {
      await mB.dispose();
      await sB.close();
      final storage = _ObservedResumeStorage(_mem());
      sB = storage;
      await sB.open(password: 'fixture', createIfMissing: true);
      await sB.upsertContact(
        Contact(nodeId: a, status: ContactStatus.accepted),
      );
      mB = _makeService(
        tB,
        sB,
        streamRangeParallelism: route.endsWith('range') ? 1 : null,
      )..start();
      tB.streamOpensFail = route == 'datagram';
      tA.dropPieceChunks = route != 'datagram';
      const pieceSize = ContentManifest.defaultPieceSize;
      final bytes = _rnd(pieceSize + 8192, 738);
      final id = await offerToB(bytes, 'disk-recovery.bin');

      final dir = await Directory.systemTemp.createTemp('xveil-datagram-write');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/completed.bin';
      final closed = Completer<void>();
      final attempts = <int>[];
      final failed = mB.contentDownloadFailed.firstWhere((cid) => cid == id);
      failed.ignore();
      final denied = plaintext
          ? mB.contentDownloadDestinationAccessDenied.first
          : null;
      denied?.ignore();
      if (plaintext) {
        final sink = (await veilPlainFileSinkOpener(path))!;
        addTearDown(sink.close);
        expect(
          await mB.downloadContentToFile(
            a,
            id,
            path,
            write: (offset, piece) async {
              attempts.add(offset ~/ pieceSize);
              if (offset > 0) {
                throw FileSystemException(
                  'Write refused',
                  null,
                  OSError('Access denied', Platform.isWindows ? 5 : 13),
                );
              }
              await sink.write(offset, piece);
            },
            close: () async {
              await sink.close();
              if (!closed.isCompleted) closed.complete();
            },
          ),
          ContentDownloadResult.started,
        );
      } else {
        storage.beforeFilePiece = (index) {
          attempts.add(index);
          if (index > 0) {
            throw const FileSystemException('Storage temporarily full');
          }
        };
        final anySource = route == 'any-source range';
        final result = anySource
            ? await mB.downloadContentFromAny([a], id)
            : await mB.downloadContent(a, id);
        expect(
          result,
          anySource
              ? ContentDownloadResult.noOffer
              : ContentDownloadResult.started,
        );
      }

      await failed.timeout(const Duration(seconds: 4));
      if (denied != null) {
        expect(await denied.timeout(const Duration(seconds: 2)), path);
        await closed.future.timeout(const Duration(seconds: 2));
      }
      expect(attempts, [0, 1]);
      if (route != 'datagram') expect(tB.openStreamAttempts[a.hex], 1);
      expect(await mB.pendingAutoResumeContentIds(), [id]);
      expect(await mB.contentSavedPath(id), isNull);
      expect(await sB.hasFile(id), isFalse);
      expect(
        plaintext
            ? await File(path).readAsBytes()
            : await sB.readFileRange(id, 0, pieceSize),
        bytes.sublist(0, pieceSize),
      );

      await mB.dispose();
      tA.dropPieceChunks = false;
      tB.streamOpensFail = true;
      attempts.clear();
      storage.beforeFilePiece = attempts.add;
      mB = _makeService(tB, sB)..downloadResumeStartDelay = Duration.zero;
      if (plaintext) {
        final identity = plainDownloadDestinationIdentity(path)!;
        mB.plainFileSinkOpener = (target, {bool resume = false}) async {
          final sink = (await veilPlainFileSinkOpener(
            target,
            resume: resume,
            expectedIdentity: identity,
          ))!;
          return (
            read: sink.read,
            close: sink.close,
            write: (offset, piece) async {
              attempts.add(offset ~/ pieceSize);
              await sink.write(offset, piece);
            },
          );
        };
      }
      final requested = <List<int>?>[];
      tB.observeSend = (_, payload) {
        final envelope = WireEnvelope.decode(payload);
        if (envelope.kind != WireKind.pieceRequest) return;
        final request = parsePieceRequest(envelope.body);
        if (request.contentId == id) requested.add(request.indices);
      };
      final received = mB.contentReceived.firstWhere((e) => e.contentId == id);
      received.ignore();
      mB.start();
      expect(
        (await received.timeout(const Duration(seconds: 8))).savedToPath,
        plaintext ? path : null,
      );
      expect(
        plaintext ? await File(path).readAsBytes() : await sB.loadFile(id),
        bytes,
      );
      expect(attempts, [1]);
      expect(requested.first, [1]);
    });
  }

  test('a range write failure stops the other open ranges', () async {
    await mB.dispose();
    const pieceSize = ContentManifest.defaultPieceSize;
    mB = MessagingService(
      tB,
      sB,
      plainFileStream: true,
      streamRangeParallelism: 2,
      streamRangeTargetBytes: pieceSize,
    )..start();
    tA.dropPieceChunks = true;
    final id = await offerToB(_rnd(2 * pieceSize + 8192, 739), 'ranges.bin');
    final directory = await Directory.systemTemp.createTemp(
      'xveil-range-write-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/download.bin');
    final sink = (await veilPlainFileSinkOpener(file.path))!;
    addTearDown(sink.close);

    final requested = <int>{};
    final bothRequested = Completer<void>();
    tB.onStreamWrite = (number) {
      requested.add(number);
      if (requested.length == 2 && !bothRequested.isCompleted) {
        bothRequested.complete();
      }
    };
    final aborted = <int>{};
    tB.onStreamAbort = aborted.add;
    var writes = 0;
    final failed = mB.contentDownloadFailed.firstWhere((cid) => cid == id);
    final denied = mB.contentDownloadDestinationAccessDenied.first;
    failed.ignore();
    denied.ignore();
    expect(
      await mB.downloadContentToFile(
        a,
        id,
        file.path,
        write: (_, _) async {
          writes++;
          await bothRequested.future.timeout(const Duration(seconds: 3));
          throw FileSystemException(
            'Write refused',
            null,
            OSError('Access denied', Platform.isWindows ? 5 : 13),
          );
        },
        close: sink.close,
      ),
      ContentDownloadResult.started,
    );
    await failed.timeout(const Duration(seconds: 5));
    expect(await denied.timeout(const Duration(seconds: 1)), file.path);
    expect(writes, 1);
    expect(requested, {1, 2});
    expect(aborted, {1, 2});
    expect(await mB.pendingAutoResumeContentIds(), [id]);
  });

  for (final anySource in [false, true]) {
    test('a failed download preparation releases the destination after '
        'a close error (any source=$anySource)', () async {
      await mB.dispose();
      await sB.close();
      final storage = _ObservedResumeStorage(_mem());
      sB = storage;
      await sB.open(password: 'fixture', createIfMissing: true);
      await sB.upsertContact(
        Contact(nodeId: a, status: ContactStatus.accepted),
      );
      mB = _makeService(tB, sB)..start();

      final bytes = _rnd(400000, 206);
      final id = await offerToB(bytes, 'resume-after-close-error.bin');
      final directory = await Directory.systemTemp.createTemp(
        'xveil-download-preparation-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/download.bin');
      final sink = (await veilPlainFileSinkOpener(file.path))!;
      addTearDown(sink.close);
      final originalFailure = StateError('Cannot read the contact');
      storage.afterContactLookup = (_) async => throw originalFailure;
      var closes = 0;
      Future<void> close() async {
        closes++;
        await sink.close();
        throw const FileSystemException('Cannot close the destination');
      }

      final preparing = anySource
          ? mB.downloadContentToFileFromAny(
              [a],
              id,
              file.path,
              write: sink.write,
              close: close,
            )
          : mB.downloadContentToFile(
              a,
              id,
              file.path,
              write: sink.write,
              close: close,
            );
      await expectLater(preparing, throwsA(same(originalFailure)));
      expect(closes, 1);
      expect(await mB.pendingAutoResumeContentIds(), [id]);

      // Another path has already stored the bytes. A reconnect should export
      // them through a new handle while this service is still running.
      storage.afterContactLookup = null;
      cutLink();
      await sB.storeFile(id, bytes);
      final saved = mB.contentReceived.firstWhere(
        (event) => event.contentId == id,
      );
      saved.ignore();
      await mB.reconcileOnConnect();
      expect(
        (await saved.timeout(const Duration(seconds: 4))).savedToPath,
        file.path,
      );
      expect(await file.readAsBytes(), bytes);
    });
  }

  for (final stream in [false, true]) {
    test('a refused download close reports the destination and retains bytes '
        '(stream=$stream)', () async {
      tB.streamOpensFail = !stream;
      final bytes = _rnd(32000, 202);
      final id = await offerToB(bytes, 'close-refused.bin');
      tA.dropPieceChunks = stream;
      final directory = await Directory.systemTemp.createTemp(
        'xveil-download-close-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/download.bin');
      final sink = (await veilPlainFileSinkOpener(file.path))!;
      addTearDown(sink.close);
      final failures = mB.contentDownloadFailed.firstWhere((cid) => cid == id);
      final denied = mB.contentDownloadDestinationAccessDenied.first;
      failures.ignore();
      denied.ignore();
      final received = <String>[];
      final receivedSub = mB.contentReceived.listen(
        (event) => received.add(event.contentId),
      );
      addTearDown(receivedSub.cancel);

      expect(
        await mB.downloadContentToFile(
          a,
          id,
          file.path,
          write: sink.write,
          close: () async {
            await sink.close();
            throw FileSystemException(
              'Closing the destination was denied',
              null,
              OSError('Access denied', Platform.isWindows ? 5 : 13),
            );
          },
        ),
        ContentDownloadResult.started,
      );
      await failures.timeout(const Duration(seconds: 5));
      expect(await denied.timeout(const Duration(seconds: 1)), file.path);
      expect(received, isNot(contains(id)));
      expect(await mB.contentSavedPath(id), isNull);
      expect(await file.readAsBytes(), bytes);
      expect(await mB.pendingAutoResumeContentIds(), [id]);
    });
  }

  for (final source in ['stream', 'range', 'datagrams', 'container']) {
    test(
      'a refused disk flush keeps the download recoverable ($source)',
      () async {
        if (source == 'range') {
          await mB.dispose();
          mB = MessagingService(
            tB,
            sB,
            contentPacing: Duration.zero,
            plainFileStream: true,
            streamRangeEnabled: true,
            streamRangeParallelism: 2,
          )..start();
        }
        final bytes = _rnd(
          source == 'range' ? 2 * ContentManifest.defaultPieceSize + 1 : 32000,
          204,
        );
        final id = await offerToB(bytes, 'flush-refused.bin');
        if (source == 'container') {
          final stored = mB.contentReceived.firstWhere(
            (e) => e.contentId == id,
          );
          stored.ignore();
          await mB.downloadContent(a, id);
          await stored.timeout(const Duration(seconds: 5));
          cutLink();
        } else {
          tB.streamOpensFail = source == 'datagrams';
          tA.dropPieceChunks = source != 'datagrams';
        }

        final dir = await Directory.systemTemp.createTemp(
          'xveil-flush-refused-',
        );
        addTearDown(() => dir.delete(recursive: true));
        final path = '${dir.path}/completed.bin';
        final download = await NewPlainDownload.open(path);
        addTearDown(download.close);
        final entered = Completer<void>();
        final release = Completer<void>();
        final received = <String>[];
        final premature = Completer<void>();
        final sub = mB.contentReceived.listen((e) {
          if (e.contentId != id) return;
          received.add(e.contentId);
          if (!premature.isCompleted) premature.complete();
        });
        addTearDown(sub.cancel);
        final failed = mB.contentDownloadFailed.firstWhere((cid) => cid == id);
        failed.ignore();
        final attempt = mB.downloadContentToFile(
          a,
          id,
          path,
          destinationIdentity: download.identity,
          write: download.write,
          flush: () async {
            entered.complete();
            await release.future;
            throw FileSystemException('Writeback failed', path);
          },
          close: download.close,
        );
        attempt.ignore();
        try {
          expect(
            await Future.any([
              entered.future.then((_) => true),
              premature.future.then((_) => false),
            ]).timeout(const Duration(seconds: 5)),
            isTrue,
            reason: 'confirmation of writeback must precede completion',
          );
          expect(await mB.contentSavedPath(id), isNull);
          expect(received, isEmpty);
        } finally {
          release.complete();
          await attempt;
        }
        await failed.timeout(const Duration(seconds: 5));
        expect(await File(path).readAsBytes(), bytes);
        expect(await mB.contentSavedPath(id), isNull);
        expect(await mB.pendingAutoResumeContentIds(), [id]);
        expect(received, isEmpty);

        cutLink();
        await mB.dispose();
        tB.openStreamAttempts.clear();
        mB = _makeService(tB, sB)..downloadResumeStartDelay = Duration.zero;
        final recovered = mB.contentReceived.firstWhere(
          (e) => e.contentId == id,
        );
        recovered.ignore();
        mB.start();
        expect(
          (await recovered.timeout(const Duration(seconds: 5))).savedToPath,
          path,
        );
        expect(await mB.contentSavedPath(id), path);
        expect(tB.openStreamAttempts, isEmpty);
        expect(await File(path).readAsBytes(), bytes);
      },
    );
  }

  for (final fromContainer in [false, true]) {
    test('a refused saved path never reports full progress '
        '(from container=$fromContainer)', () async {
      await mB.dispose();
      await sB.close();
      final storage = _ObservedResumeStorage(_mem());
      sB = storage;
      await sB.open(password: 'fixture', createIfMissing: true);
      await sB.upsertContact(
        Contact(nodeId: a, status: ContactStatus.accepted),
      );
      mB = _makeService(tB, sB)..start();

      final bytes = _rnd(32000, 203);
      final id = await offerToB(bytes, 'final-progress.bin');
      if (fromContainer) {
        final stored = mB.contentReceived.firstWhere((e) => e.contentId == id);
        stored.ignore();
        await mB.downloadContent(a, id);
        await stored.timeout(const Duration(seconds: 5));
        expect(await sB.loadFile('mf:$id'), isNotNull);
        cutLink();
      } else {
        tB.streamOpensFail = true;
      }

      final dir = await Directory.systemTemp.createTemp('xveil-final-progress');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/completed.bin';
      final sink = (await veilPlainFileSinkOpener(path))!;
      addTearDown(sink.close);
      storage.refuseSavedPathFor = id;
      var progressComplete = 0;
      var received = 0;
      final progressSub = mB.contentProgress.listen((e) {
        if (e.contentId == id && e.done >= e.total) progressComplete++;
      });
      addTearDown(progressSub.cancel);
      final receivedSub = mB.contentReceived.listen((e) {
        if (e.contentId == id) received++;
      });
      addTearDown(receivedSub.cancel);
      final failed = mB.contentDownloadFailed.firstWhere((cid) => cid == id);
      failed.ignore();
      await mB.downloadContentToFile(
        a,
        id,
        path,
        write: sink.write,
        close: sink.close,
      );
      await failed.timeout(const Duration(seconds: 5));
      await pumpEventQueue();

      expect(await File(path).readAsBytes(), bytes);
      expect(await mB.contentSavedPath(id), isNull);
      expect(await mB.pendingAutoResumeContentIds(), [id]);
      expect(received, 0);
      expect(progressComplete, 0);

      cutLink();
      await mB.dispose();
      tB.openStreamAttempts.clear();
      storage.refuseSavedPathFor = null;
      var recoveryWrites = 0;
      final identity = plainDownloadDestinationIdentity(path)!;
      mB = _makeService(tB, sB)
        ..downloadResumeStartDelay = Duration.zero
        ..plainFileSinkOpener = (target, {bool resume = false}) async {
          final reopened = (await veilPlainFileSinkOpener(
            target,
            resume: resume,
            expectedIdentity: identity,
          ))!;
          return (
            read: reopened.read,
            close: reopened.close,
            write: (offset, bytes) async {
              recoveryWrites++;
              await reopened.write(offset, bytes);
            },
          );
        };
      final recovered = mB.contentReceived.firstWhere((e) => e.contentId == id);
      recovered.ignore();
      final completedProgress = mB.contentProgress.firstWhere(
        (e) => e.contentId == id && e.done == e.total,
      );
      completedProgress.ignore();
      mB.start();

      expect(
        (await recovered.timeout(const Duration(seconds: 5))).savedToPath,
        path,
      );
      await completedProgress.timeout(const Duration(seconds: 5));
      expect(await mB.contentSavedPath(id), path);
      expect(await File(path).readAsBytes(), bytes);
      expect(recoveryWrites, 0);
      expect(tB.openStreamAttempts, isEmpty);
    });
  }

  test(
    'a refused saved path keeps a finished plaintext download recoverable',
    () async {
      await mB.dispose();
      await sB.close();
      final storage = _ObservedResumeStorage(_mem());
      sB = storage;
      await sB.open(password: 'fixture', createIfMissing: true);
      await sB.upsertContact(
        Contact(nodeId: a, status: ContactStatus.accepted),
      );
      mB = _makeService(tB, sB)..start();

      final bytes = _rnd(32000, 202);
      final id = await offerToB(bytes, 'saved-path-recovery.bin');
      final dir = Directory.systemTemp.createTempSync('xveil-saved-path-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/completed.bin';
      final sink = (await veilPlainFileSinkOpener(path))!;
      storage.refuseSavedPathFor = id;
      final firstAttempt = Completer<bool>();
      final received = mB.contentReceived
          .where((event) => event.contentId == id)
          .listen((_) => firstAttempt.complete(true));
      final failed = mB.contentDownloadFailed
          .where((contentId) => contentId == id)
          .listen((_) => firstAttempt.complete(false));
      try {
        await mB.downloadContentToFile(
          a,
          id,
          path,
          write: sink.write,
          close: sink.close,
        );
        expect(
          await firstAttempt.future.timeout(const Duration(seconds: 5)),
          isFalse,
        );
      } finally {
        await received.cancel();
        await failed.cancel();
        await sink.close();
      }
      expect(await File(path).readAsBytes(), bytes);
      expect(await mB.contentSavedPath(id), isNull);
      expect(await mB.pendingAutoResumeContentIds(), [id]);

      cutLink();
      tB.openStreamAttempts.clear();
      tB.sendsTo.clear();
      final retry = (await veilPlainFileSinkOpener(
        path,
        resume: true,
        expectedIdentity: plainDownloadDestinationIdentity(path),
      ))!;
      var closes = 0;
      final retryFailed = mB.contentDownloadFailed.firstWhere(
        (contentId) => contentId == id,
      );
      try {
        expect(
          await mB.downloadContentToFileFromAny(
            [a],
            id,
            path,
            write: (_, _) async =>
                fail('the verified file must not be rewritten'),
            close: () async {
              closes++;
              await retry.close();
            },
            read: retry.read,
          ),
          ContentDownloadResult.noOffer,
        );
        await retryFailed.timeout(const Duration(seconds: 5));
      } finally {
        await retry.close();
      }
      expect(closes, 1);
      expect(await mB.contentSavedPath(id), isNull);
      expect(await File(path).readAsBytes(), bytes);
      expect(await mB.pendingAutoResumeContentIds(), [id]);
      expect(tB.openStreamAttempts, isEmpty);
      expect(tB.sendsTo, isEmpty);

      await mB.dispose();
      tB.openStreamAttempts.clear();
      storage.refuseSavedPathFor = null;
      mB = _makeService(tB, sB)..downloadResumeStartDelay = Duration.zero;
      final recovered = mB.contentReceived.firstWhere(
        (event) => event.contentId == id,
      );
      mB.start();
      expect(
        (await recovered.timeout(const Duration(seconds: 5))).savedToPath,
        path,
      );
      expect(await mB.contentSavedPath(id), path);
      expect(await File(path).readAsBytes(), bytes);
      expect(tB.openStreamAttempts, isEmpty);
      await mB.dispose();
      mB = _makeService(tB, sB);
      expect(await mB.pendingAutoResumeContentIds(), isEmpty);
    },
  );

  for (final restart in [false, true]) {
    test(
      'a damaged stored copy falls back to the holder (restart: $restart)',
      () async {
        final bytes = _rnd(400000, 219);
        const name = 'repair-export.bin';
        final id = await offerToB(bytes, name);
        final manifest = ContentManifest.fromBytes(name, bytes);
        expect(manifest.contentId, id);
        final dir = await Directory.systemTemp.createTemp(
          'xveil-export-repair',
        );
        addTearDown(() => dir.delete(recursive: true));
        final file = File('${dir.path}/selected.bin')
          ..createSync(exclusive: true);

        if (restart) {
          cutLink();
          await mB.downloadContentToFile(
            a,
            id,
            file.path,
            write: (_, _) async => fail('the network is offline'),
            close: () async {},
          );
          expect(await mB.pendingAutoResumeContentIds(), [id]);
          await mB.dispose();
          healLink();
          mB = _makeService(tB, sB)..downloadResumeStartDelay = Duration.zero;
        }

        final damaged = Uint8List.fromList(bytes)..[manifest.pieceSize] ^= 0xff;
        await sB.storeFile(id, damaged);
        await sB.storeFile(
          'mf:$id',
          utf8.encode(jsonEncode(manifest.toJson())),
        );
        expect(await sB.hasFile(id), isTrue);
        tB.openStreamAttempts.clear();
        final saved = mB.contentReceived.firstWhere((e) => e.contentId == id);
        saved.ignore();
        if (restart) {
          mB.start();
        } else {
          final sink = (await veilPlainFileSinkOpener(
            file.path,
            resume: true,
            expectedIdentity: plainDownloadDestinationIdentity(file.path),
          ))!;
          await mB.downloadContentToFile(
            a,
            id,
            file.path,
            write: (offset, piece) {
              expect(
                piece,
                Uint8List.sublistView(bytes, offset, offset + piece.length),
              );
              return sink.write(offset, piece);
            },
            close: sink.close,
          );
        }

        expect(
          (await saved.timeout(const Duration(seconds: 5))).savedToPath,
          file.path,
        );
        expect(manifest.verifyWhole(await file.readAsBytes()), isTrue);
        expect(await mB.contentSavedPath(id), file.path);
        expect(tB.openStreamAttempts[a.hex], greaterThan(0));
      },
    );
  }

  for (final (previousFile, lostAtOpen, extraByte) in [
    (null, false, false),
    ('another path', false, false),
    ('same path', false, false),
    (null, true, false),
    (null, false, true),
  ]) {
    test(
      'pending external save survives other copies '
      '(previous file=$previousFile, lost at open=$lostAtOpen, extra byte=$extraByte)',
      () async {
        final localCopy = previousFile == null;
        final samePath = previousFile == 'same path';
        await mB.dispose();
        await sB.close();
        final storage = _ObservedResumeStorage(_mem());
        sB = storage;
        await sB.open(password: 'fixture', createIfMissing: true);
        await sB.upsertContact(
          Contact(nodeId: a, status: ContactStatus.accepted),
        );
        mB = _makeService(tB, sB)..start();

        final data = _rnd(400000, 202);
        final cid = await offerToB(data, 'another-destination.bin');
        final dir = await Directory.systemTemp.createTemp('xveil-resume-copy');
        addTearDown(() => dir.delete(recursive: true));
        final destination = File('${dir.path}/selected.bin')
          ..createSync(exclusive: true);
        final previous = File('${dir.path}/previous.bin');
        cutLink();
        await mB.downloadContentToFile(
          a,
          cid,
          destination.path,
          write: (_, _) async => fail('the source is offline'),
          close: () async {},
        );
        expect(await mB.pendingAutoResumeContentIds(), [cid]);
        await mB.dispose();
        if (localCopy) {
          await sB.storeFile(cid, data);
          if (lostAtOpen) {
            healLink();
          } else {
            await sB.upsertContact(
              Contact(nodeId: a, status: ContactStatus.blocked),
            );
          }
        } else {
          final saved = samePath ? destination : previous;
          await saved.writeAsBytes(
            samePath ? Uint8List.sublistView(data, 0, 100) : data,
          );
          await sB.putSetting('saved:$cid', saved.path);
          healLink();
        }
        tB.openStreamAttempts.clear();
        tB.sendsTo.clear();

        final settled = Completer<void>();
        storage.onRegistryWrite = (bytes) {
          if ((jsonDecode(utf8.decode(bytes)) as List).isEmpty &&
              !settled.isCompleted) {
            settled.complete();
          }
        };
        mB = _makeService(tB, sB)..downloadResumeStartDelay = Duration.zero;
        final oversized = Uint8List(data.length + 1);
        if (extraByte) await destination.writeAsBytes(oversized);
        if (lostAtOpen) {
          mB.plainFileSinkOpener = (path, {bool resume = false}) async {
            await sB.deleteStoredFile(cid);
            return veilPlainFileSinkOpener(
              path,
              resume: resume,
              expectedIdentity: plainDownloadDestinationIdentity(path),
            );
          };
        }
        if (extraByte) {
          final failed = mB.contentDownloadFailed.firstWhere((id) => id == cid);
          mB.start();
          await failed.timeout(const Duration(seconds: 5));
          expect(await mB.pendingAutoResumeContentIds(), [cid]);
          expect(await mB.contentSavedPath(cid), isNull);
          expect(tB.openStreamAttempts, isEmpty);
          expect(tB.sendsTo, isEmpty);
          expect(await destination.readAsBytes(), oversized);
          return;
        }
        mB.start();
        await settled.future.timeout(const Duration(seconds: 5));
        expect(await mB.contentSavedPath(cid), destination.path);
        expect(await destination.readAsBytes(), data);
        expect(await mB.pendingAutoResumeContentIds(), isEmpty);
        if (localCopy && !lostAtOpen) {
          expect(tB.openStreamAttempts, isEmpty);
          expect(tB.sendsTo, isEmpty);
        } else {
          if (!localCopy && !samePath) {
            expect(await previous.readAsBytes(), data);
          }
          expect(tB.openStreamAttempts, isNotEmpty);
        }
      },
    );
  }

  for (final withManifest in [true, false]) {
    test('resuming a local export writes only the missing suffix '
        '(stored manifest=$withManifest)', () async {
      const blockSize = 1024 * 1024;
      final bytes = _rnd(blockSize + 32, 205);
      final manifest = ContentManifest.fromBytes('local-export.bin', bytes);
      final id = manifest.contentId;
      await sB.storeFile(id, bytes);
      if (withManifest) {
        await sB.storeFile(
          'mf:$id',
          Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
        );
      }
      cutLink();
      final dir = await Directory.systemTemp.createTemp('xveil-export-resume');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/completed.bin');
      const matchingBytes = blockSize + 6;
      await file.writeAsBytes(Uint8List.sublistView(bytes, 0, matchingBytes));
      final reopened = (await veilPlainFileSinkOpener(
        file.path,
        resume: true,
        expectedIdentity: plainDownloadDestinationIdentity(file.path),
      ))!;
      addTearDown(reopened.close);
      final writes = <(int, int)>[];

      expect(
        await mB.downloadContentToFileFromAny(
          const [],
          id,
          file.path,
          write: (offset, data) {
            writes.add((offset, data.length));
            return reopened.write(offset, data);
          },
          close: reopened.close,
          read: reopened.read,
        ),
        ContentDownloadResult.started,
      );

      expect(writes, [(matchingBytes, bytes.length - matchingBytes)]);
      expect(await file.readAsBytes(), bytes);
      expect(await mB.contentSavedPath(id), file.path);
      expect(tB.openStreamAttempts, isEmpty);
    });
  }

  test(
    'a resumed local export rejects a replacement made during close',
    () async {
      final bytes = _rnd(32000, 206);
      final id = ContentManifest.fromBytes('moved-export.bin', bytes).contentId;
      await sB.storeFile(id, bytes);
      cutLink();
      final dir = await Directory.systemTemp.createTemp(
        'xveil-export-replaced',
      );
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/completed.bin';
      final file = File(path);
      await file.writeAsBytes(bytes);
      final reopened = (await veilPlainFileSinkOpener(
        path,
        resume: true,
        expectedIdentity: plainDownloadDestinationIdentity(path),
      ))!;
      addTearDown(reopened.close);
      final moved = File('${dir.path}/original.bin');
      const replacement = 'replacement';

      expect(
        await mB.downloadContentToFileFromAny(
          const [],
          id,
          path,
          write: (_, _) async => fail('the original file is already complete'),
          close: () async {
            await reopened.close();
            await file.rename(moved.path);
            await file.writeAsString(replacement);
          },
          read: reopened.read,
        ),
        ContentDownloadResult.noOffer,
      );

      expect(await mB.contentSavedPath(id), isNull);
      expect(await mB.pendingAutoResumeContentIds(), contains(id));
      expect(await file.readAsString(), replacement);
      expect(await moved.readAsBytes(), bytes);
    },
  );

  test(
    'a live container download completes the pending external save',
    () async {
      final data = _rnd(32000, 203);
      const name = 'container-arrives-first.bin';
      final cid = await offerToB(data, name);
      final dir = await Directory.systemTemp.createTemp(
        'xveil-resume-live-copy',
      );
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/selected.bin')
        ..createSync(exclusive: true);
      cutLink();
      await mB.downloadContentToFile(
        a,
        cid,
        file.path,
        write: (_, _) async => fail('the source is offline'),
        close: () async {},
      );
      expect(await mB.pendingAutoResumeContentIds(), [cid]);
      await mB.dispose();

      healLink();
      mB = _makeService(tB, sB)
        ..downloadResumeStartDelay = const Duration(hours: 1);
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: data.length),
      );
      final openEntered = Completer<String>();
      final releaseOpen = Completer<void>();
      final stored = Completer<void>();
      final saved = Completer<String>();
      mB.plainFileSinkOpener = (path, {bool resume = false}) async {
        if (!openEntered.isCompleted) openEntered.complete(path);
        await releaseOpen.future;
        return veilPlainFileSinkOpener(
          path,
          resume: resume,
          expectedIdentity: plainDownloadDestinationIdentity(path),
        );
      };
      final arrivals = mB.contentReceived
          .where((event) => event.contentId == cid)
          .listen((event) {
            final path = event.savedToPath;
            if (path == null) {
              if (!stored.isCompleted) stored.complete();
            } else if (!saved.isCompleted) {
              saved.complete(path);
            }
          });
      addTearDown(arrivals.cancel);
      mB.start();
      tB.openStreamAttempts.clear();
      try {
        expect(
          await mA.sendFileStreaming(
            b,
            name,
            data.length,
            (offset, count) async =>
                Uint8List.sublistView(data, offset, offset + count),
            close: () async {},
          ),
          cid,
        );
        await stored.future.timeout(const Duration(seconds: 5));
        await pumpEventQueue();
        expect(await sB.hasFile(cid), isTrue);
        expect(await mB.pendingAutoResumeContentIds(), [cid]);
        expect(
          await openEntered.future.timeout(const Duration(seconds: 5)),
          file.path,
        );
      } finally {
        releaseOpen.complete();
      }
      expect(await saved.future.timeout(const Duration(seconds: 5)), file.path);
      expect(await file.readAsBytes(), data);
      expect(tB.openStreamAttempts, isEmpty);
      await mB.dispose();
      mB = _makeService(tB, sB);
      expect(await mB.pendingAutoResumeContentIds(), isEmpty);
    },
  );

  test('plain-file download interrupted by shutdown re-drives to the SAME '
      'destination path across a service restart', () async {
    final data = _rnd(400000, 17);
    final cid = await offerToB(data, 'save.bin');
    final dir = await Directory.systemTemp.createTemp('xveil-resume-test');
    final path = '${dir.path}/save.bin';
    addTearDown(() async {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });

    cutLink();
    final raf = await File(path).open(mode: FileMode.write);
    var closed = false;
    await mB.downloadContentToFile(
      a,
      cid,
      path,
      write: (o, bytes) async {
        await raf.setPosition(o);
        await raf.writeFrom(bytes);
      },
      close: () async {
        if (closed) return;
        closed = true;
        await raf.close();
      },
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(await mB.pendingAutoResumeContentIds(), contains(cid));
    await mB.dispose();
    if (!closed) {
      closed = true;
      await raf.close();
    }

    healLink();
    final mB2 = _makeService(tB, sB);
    _shrinkResumeDelays(mB2);
    final got = mB2.contentReceived.firstWhere((e) => e.contentId == cid);
    mB2.start();
    try {
      final ev = await got.timeout(const Duration(seconds: 20));
      expect(ev.savedToPath, path);
      expect(await File(path).readAsBytes(), data);
    } finally {
      await mB2.dispose();
      mB = _makeService(tB, sB);
    }
  }, timeout: const Timeout(Duration(minutes: 1)));
}
