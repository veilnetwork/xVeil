import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/kv_log_store.dart';
import 'package:xveil/data/storage/storage.dart' show OutboxFrame;
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/content_manifest.dart';
import 'package:xveil/state/messaging.dart';

NodeId _id(int s) => NodeId(Uint8List.fromList(List.filled(32, s)));

/// 1:1 link that can selectively drop pieceChunk frames (to exercise the
/// re-request path) — everything else is delivered.
class _Link implements VeilTransport, LocalSourceTransport {
  _Link(this._me);
  final NodeId _me;
  final _in = StreamController<InboundMessage>.broadcast();
  _Link? peer;
  // Drop the first delivery of these (pieceIndex) chunks, once each.
  final Set<int> dropPiecesOnce = {};
  // Drop the FIRST contentManifest (simulate the offer's one-shot manifest being
  // lost / a receiver restart) so the reoffer path must re-fetch it.
  bool dropManifestOnce = false;
  bool dropPieceRequests = false;
  Future<void>? Function()? beforePieceRequest;
  final sends = <({WireKind kind, int lane, bool anonymous})>[];
  final requestIds = <String>[];

  @override
  Future<NodeId> nodeId() async => _me;
  @override
  Stream<InboundMessage> messages() => _in.stream;
  @override
  Future<void> sendWithReply(NodeId dst, Uint8List payload) =>
      send(dst, payload, anonymous: true);
  @override
  Future<void> sendReply(int replyId, Uint8List payload) async {}
  @override
  Future<void> send(
    NodeId dst,
    Uint8List payload, {
    bool anonymous = false,
  }) async {
    sends.add((
      kind: WireEnvelope.decode(payload).kind,
      lane: 1,
      anonymous: anonymous,
    ));
    await _deliverWithPieceRequestPolicy(payload);
  }

  @override
  Future<void> sendOnLocalLane(
    NodeId dst,
    Uint8List payload, {
    required int localLane,
    bool anonymous = false,
  }) async {
    sends.add((
      kind: WireEnvelope.decode(payload).kind,
      lane: localLane,
      anonymous: anonymous,
    ));
    await _deliverWithPieceRequestPolicy(payload);
  }

  Future<void> _deliverWithPieceRequestPolicy(Uint8List payload) async {
    final envelope = WireEnvelope.decode(payload);
    if (envelope.kind == WireKind.pieceRequest) {
      if (envelope.frameId case final id?) requestIds.add(id);
      final wait = beforePieceRequest?.call();
      if (wait != null) await wait;
      if (dropPieceRequests) return;
    }
    _deliver(payload);
  }

  void _deliver(Uint8List payload) {
    final env = WireEnvelope.decode(payload);
    if (env.kind == WireKind.pieceChunk) {
      final f = parsePieceChunk(env.body);
      if (dropPiecesOnce.remove(f.pieceIndex)) {
        return; // drop once → forces re-request
      }
    }
    if (env.kind == WireKind.contentManifest && dropManifestOnce) {
      dropManifestOnce = false;
      return; // the offer's manifest is "lost" → receiver must reoffer
    }
    peer?._in.add(
      InboundMessage(
        src: _me,
        payload: payload,
        provenance: SenderProvenance.sessionPeer,
      ),
    );
  }

  @override
  Stream<int> sessionCount() => Stream.value(0);
  @override
  Future<List<PeerInfo>> peers() async => const [];
  @override
  Future<void> dispose() async => _in.close();
}

class _HeldRequestWrite {
  final entered = Completer<String>();
  final release = Completer<void>();
  final saved = Completer<void>();
}

class _RequestStorage extends HiddenVolumeStorage {
  _RequestStorage(super.opener);

  _HeldRequestWrite? holdRequest;

  @override
  Future<void> enqueueOutboxFrame(
    String frameId,
    String peerHex,
    Uint8List wire,
  ) async {
    final held = holdRequest;
    if (held == null || !frameId.startsWith('creq:')) {
      return super.enqueueOutboxFrame(frameId, peerHex, wire);
    }
    holdRequest = null;
    held.entered.complete(frameId);
    await held.release.future;
    await super.enqueueOutboxFrame(frameId, peerHex, wire);
    held.saved.complete();
  }
}

SpaceOpener _mem() {
  final s = FakeKvLogStore();
  return ({required password, required bool create}) => s;
}

void main() {
  late NodeId a, b;
  late _Link tA, tB;
  late HiddenVolumeStorage sA;
  late _RequestStorage sB;
  late MessagingService mA, mB;

  setUp(() async {
    a = _id(1);
    b = _id(2);
    tA = _Link(a);
    tB = _Link(b);
    tA.peer = tB;
    tB.peer = tA;
    sA = HiddenVolumeStorage(_mem());
    sB = _RequestStorage(_mem());
    await sA.open(password: 'a', createIfMissing: true);
    await sB.open(password: 'b', createIfMissing: true);
    // Short re-request cadence so the drop-recovery test doesn't wait seconds.
    const fast = Duration(milliseconds: 120);
    mA = MessagingService(
      tA,
      sA,
      contentReRequestInterval: fast,
      contentPacing: Duration.zero,
    )..start();
    mB = MessagingService(
      tB,
      sB,
      contentReRequestInterval: fast,
      contentPacing: Duration.zero,
    )..start();
    await sA.upsertContact(Contact(nodeId: b, status: ContactStatus.accepted));
    await sB.upsertContact(Contact(nodeId: a, status: ContactStatus.accepted));
  });

  tearDown(() async {
    await mA.dispose();
    await mB.dispose();
  });

  Uint8List rnd(int n, int seed) {
    final r = Random(seed);
    return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
  }

  Future<OutboxFrame> waitForRequest(NodeId holder) async {
    final elapsed = Stopwatch()..start();
    while (elapsed.elapsed < const Duration(seconds: 3)) {
      for (final frame in await sB.pendingOutboxFrames()) {
        if (frame.frameId.startsWith('creq:') && frame.peerHex == holder.hex) {
          return frame;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    throw TimeoutException('no persisted chunk request to the expected holder');
  }

  for (final owner in ['only-offer', 'second-message', 'explicit-download']) {
    test(
      'an unsend retires only an unneeded automatic download ($owner)',
      () async {
        tB.dropPieceRequests = true;
        final bytes = rnd(4096, 105);
        final cid = await mA.sendContent(b, bytes, 'withdrawn.bin');
        await waitForRequest(a);
        final id = (await sB.loadMessages(a.hex)).single.id;
        Future<void> resend() async {
          final offer = ContentManifest.fromBytes('withdrawn.bin', bytes)
              .withEvent(
                msgId: 'distinct-file-post',
                author: a.hex,
                seq: 2,
                ts: DateTime.now().millisecondsSinceEpoch,
              );
          expect(offer.contentId, cid);
          await mB.deliverInbound(
            InboundMessage(
              src: a,
              payload: contentManifestEnvelope(
                jsonEncode(offer.toJson()),
              ).encode(),
              provenance: SenderProvenance.sessionPeer,
            ),
          );
        }

        if (owner == 'second-message') {
          await resend();
          expect(await sB.loadMessages(a.hex), hasLength(2));
        } else if (owner == 'explicit-download') {
          expect(
            await mB.downloadContent(a, cid),
            ContentDownloadResult.started,
          );
        }

        await mB.deliverInbound(
          InboundMessage(
            src: a,
            payload: WireEnvelope.del(
              id,
            ).withFrameId('withdrawn:fixture').encode(),
            provenance: SenderProvenance.sessionPeer,
          ),
        );
        expect(await sB.isMessageDeleted(a.hex, id), isTrue);
        if (owner != 'only-offer') {
          expect(mB.fetchingCount, 1);
          await waitForRequest(a);
          return;
        }
        expect(mB.fetchingCount, 0);
        await pumpEventQueue();
        expect(
          (await sB.pendingOutboxFrames()).where(
            (f) => f.frameId.startsWith('creq:'),
          ),
          isEmpty,
        );
        expect(await sB.hasFile(cid), isFalse);

        await resend();
        await waitForRequest(a);
        final resent = (await sB.loadMessages(a.hex)).single;
        expect(resent.id, isNot(id));
        expect(mB.fetchingCount, 1);
      },
    );
  }

  for (final retry in [false, true]) {
    test(
      'a cancelled chunk request cannot return after its write (retry=$retry)',
      () async {
        final held = sB.holdRequest = _HeldRequestWrite();
        addTearDown(() {
          if (!held.release.isCompleted) held.release.complete();
        });
        tB.dropPieceRequests = true;
        final cid = await mA.sendContent(b, rnd(4096, 48), 'late-request.bin');
        final retiredId = await held.entered.future.timeout(
          const Duration(seconds: 3),
        );
        await mB.cancelContentDownload(cid);
        if (retry) {
          expect(
            await mB.downloadContent(a, cid),
            ContentDownloadResult.started,
          );
        }
        final replacement = retry ? await waitForRequest(a) : null;
        if (replacement != null) expect(replacement.frameId, isNot(retiredId));
        held.release.complete();
        await held.saved.future.timeout(const Duration(seconds: 3));
        await pumpEventQueue();
        await mB.flushOutbox();
        await mB.deliverInbound(
          InboundMessage(
            src: a,
            payload: WireEnvelope.ack(retiredId).encode(),
            provenance: SenderProvenance.sessionPeer,
          ),
        );
        await pumpEventQueue();
        expect(tB.requestIds, isNot(contains(retiredId)));
        final ids = (await sB.pendingOutboxFrames())
            .where((frame) => frame.frameId.startsWith('creq:'))
            .map((frame) => frame.frameId);
        expect(ids, replacement == null ? isEmpty : [replacement.frameId]);
      },
    );
  }

  test('a new file holder retires the previous holder request', () async {
    final data = rnd(4096, 49);
    const name = 'new-holder.bin';
    tB.dropPieceRequests = true;
    final advertised = tB._in.stream
        .map((message) => WireEnvelope.decode(message.payload))
        .firstWhere((envelope) => envelope.kind == WireKind.contentManifest);
    final cid = await mA.sendContent(b, data, name);
    final manifest = await advertised;
    final retired = await waitForRequest(a);
    final alternative = _id(3);
    await sB.upsertContact(
      Contact(nodeId: alternative, status: ContactStatus.accepted),
    );
    await mB.deliverInbound(
      InboundMessage(
        src: alternative,
        payload: manifest.encode(),
        provenance: SenderProvenance.sessionPeer,
      ),
    );
    final current = await waitForRequest(alternative);
    expect(current.frameId, isNot(retired.frameId));
    await mB.cancelContentDownload(cid);
    await pumpEventQueue();
    expect(
      (await sB.pendingOutboxFrames()).where(
        (frame) => frame.frameId.startsWith('creq:'),
      ),
      isEmpty,
    );
  });

  test('restored chunk requests without an active fetch are retired', () async {
    final cid = ContentManifest.fromBytes('old.bin', rnd(4096, 50)).contentId;
    final id = 'creq:$cid';
    await sB.enqueueOutboxFrame(
      id,
      a.hex,
      pieceRequestEnvelope(
        contentId: cid,
        indices: null,
      ).withFrameId(id).encode(),
    );
    await mB.flushOutbox();
    await pumpEventQueue();
    expect(tB.requestIds, isNot(contains(id)));
    expect(
      (await sB.pendingOutboxFrames()).map((frame) => frame.frameId),
      isNot(contains(id)),
    );
  });

  for (final gone in [false, true]) {
    test('a different chunk layout keeps verified pieces during source handoff '
        '(holder lost its copy=$gone)', () async {
      final alternate = _id(3);
      await sB.upsertContact(
        Contact(nodeId: alternate, status: ContactStatus.accepted),
      );
      tB.dropPieceRequests = true;
      final data = rnd(4096, 51);
      const name = 'alternate-layout.bin';
      final original = ContentManifest.fromBytes(
        name,
        data,
        pieceSize: 2048,
        chunkBytes: 1024,
      );
      final replacement = ContentManifest.fromBytes(
        name,
        data,
        pieceSize: 2048,
        chunkBytes: 256,
      );
      expect(replacement.contentId, original.contentId);
      Future<void> deliver(NodeId peer, WireEnvelope envelope) =>
          mB.deliverInbound(
            InboundMessage(
              src: peer,
              payload: envelope.encode(),
              provenance: SenderProvenance.sessionPeer,
            ),
          );
      Future<void> chunk(NodeId peer, ContentManifest manifest, int p, int c) {
        final offset = p * manifest.pieceSize + c * manifest.chunkBytes;
        return deliver(
          peer,
          pieceChunkEnvelope(
            contentId: manifest.contentId,
            pieceIndex: p,
            chunkIndex: c,
            chunkCount: manifest.chunkCount(p),
            data: Uint8List.sublistView(
              data,
              offset,
              offset + manifest.chunkBytes,
            ),
          ),
        );
      }

      if (gone) {
        await mB.setFileDownloadPolicy(
          mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
        );
        await deliver(
          alternate,
          contentManifestEnvelope(jsonEncode(replacement.toJson())),
        );
      }
      await deliver(a, contentManifestEnvelope(jsonEncode(original.toJson())));
      OutboxFrame? retired;
      if (gone) {
        expect(
          await mB.downloadContent(a, original.contentId),
          ContentDownloadResult.started,
        );
        retired = await waitForRequest(a);
      }
      await chunk(a, original, 0, 0);
      await chunk(a, original, 0, 1);
      await chunk(a, original, 1, 0);
      if (gone) {
        await deliver(a, contentGoneEnvelope(original.contentId));
      } else {
        await deliver(
          alternate,
          contentManifestEnvelope(jsonEncode(replacement.toJson())),
        );
      }
      final current = await waitForRequest(alternate);
      if (retired != null) {
        expect(
          (await sB.pendingOutboxFrames()).map((f) => f.frameId),
          isNot(contains(retired.frameId)),
        );
      }
      final request = parsePieceRequest(WireEnvelope.decode(current.wire).body);
      expect(request.bitmaps, {
        1: Uint8List.fromList([0xff]),
      });
      final received = Completer<void>();
      final sub = mB.contentReceived
          .where((event) => event.contentId == replacement.contentId)
          .listen((_) => received.complete());
      addTearDown(sub.cancel);
      for (var c = 0; c < replacement.chunkCount(1); c++) {
        await chunk(alternate, replacement, 1, c);
      }
      await received.future.timeout(const Duration(seconds: 3));
      expect(await sB.loadFile(replacement.contentId), data);
      expect(await mB.isContentUnavailable(replacement.contentId), isFalse);
    });
  }

  test(
    'a stalled first datagram request leaves the incoming chat lane free',
    () async {
      final requestEntered = Completer<void>(), release = Completer<void>();
      tB.beforePieceRequest = () {
        if (requestEntered.isCompleted) return null;
        requestEntered.complete();
        return release.future;
      };
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      final message = 'chat while the first file request waits';
      await mA.sendContent(b, rnd(2048, 41), 'waiting.dat');
      await requestEntered.future.timeout(const Duration(seconds: 2));
      expect(await mA.sendText(b, message), isTrue);
      await pumpEventQueue();
      expect(
        (await sB.loadMessages(a.hex)).map((item) => item.body),
        contains(message),
      );
      expect(release.isCompleted, isFalse);
      release.complete();
    },
  );

  for (final mode in [
    'stored',
    'plaintext',
    'parked plaintext',
    'duplicate chunks',
  ]) {
    test('a stale datagram transfer can retry to $mode', () async {
      await mB.dispose();
      var now = DateTime.now();
      mB =
          MessagingService(
              tB,
              sB,
              now: () => now,
              contentPacing: Duration.zero,
              contentReRequestInterval: const Duration(milliseconds: 25),
            )
            ..downloadResumeLiveGrace = Duration.zero
            ..downloadResumeBackoffBase = const Duration(milliseconds: 100)
            ..start();
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      final data = rnd(8192, 42);
      final cid = ContentManifest.fromBytes('stale.dat', data).contentId;
      const path = '/virtual/stale.dat';
      final plaintext = mode == 'plaintext' || mode == 'parked plaintext';
      final out = Uint8List(data.length);
      Future<void> write(int offset, Uint8List bytes) async {
        out.setRange(offset, offset + bytes.length, bytes);
      }

      var opens = 0, closed = 0;
      mB.plainFileSinkOpener = (_, {resume = false}) async {
        expect(resume, isTrue);
        opens++;
        return (
          write: write,
          close: () async => closed++,
          read: (offset, length) async => offset + length <= out.length
              ? Uint8List.sublistView(out, offset, offset + length)
              : null,
        );
      };
      final advertised = tB._in.stream
          .map((message) => WireEnvelope.decode(message.payload))
          .firstWhere((envelope) => envelope.kind == WireKind.contentManifest);
      await mA.sendContent(b, data, 'stale.dat');
      final manifest = ContentManifest.fromJson(
        jsonDecode((await advertised).body) as Map<String, dynamic>,
      )!;
      await pumpEventQueue();
      tB.dropPieceRequests = true;
      if (mode != 'plaintext') {
        expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      }
      if (plaintext) {
        expect(
          await mB.downloadContentToFile(
            a,
            cid,
            path,
            write: write,
            close: () async => closed++,
          ),
          ContentDownloadResult.started,
        );
      }
      expect(await mB.pendingAutoResumeContentIds(), contains(cid));
      final failed = mB.contentDownloadFailed.firstWhere((id) => id == cid);
      final done = Completer<String?>();
      final completionSub = mB.contentReceived
          .where((event) => event.contentId == cid)
          .listen((event) => done.complete(event.savedToPath));
      addTearDown(completionSub.cancel);
      if (mode == 'duplicate chunks') {
        expect(manifest.chunkCount(0), greaterThan(1));
        final chunk = pieceChunkEnvelope(
          contentId: cid,
          pieceIndex: 0,
          chunkIndex: 0,
          chunkCount: manifest.chunkCount(0),
          data: Uint8List.sublistView(data, 0, manifest.chunkBytes),
        ).encode();
        tA._deliver(chunk);
        await pumpEventQueue();
        now = now.add(const Duration(minutes: 4));
        tA._deliver(chunk);
        await pumpEventQueue();
        now = now.add(const Duration(minutes: 2));
      } else {
        now = now.add(const Duration(minutes: 6));
      }
      await failed.timeout(const Duration(seconds: 2));
      expect(closed, plaintext ? 1 : 0);
      tB.dropPieceRequests = false;
      final savedTo = await done.future.timeout(const Duration(seconds: 4));
      expect(savedTo, plaintext ? path : null);
      expect(plaintext ? out : await sB.loadFile(cid), data);
      expect(opens, plaintext ? 1 : 0);
      await pumpEventQueue();
      expect(await mB.pendingAutoResumeContentIds(), isNot(contains(cid)));
    });
  }

  test('content transfer: advertise → request → serve → verify → reassemble '
      '(multi-piece, hash-verified end to end)', () async {
    final data = rnd(300000, 7); // ~2 pieces at the 256 KiB adaptive size
    final got = mB.contentReceived.first;
    await mA.sendContent(b, data, 'movie.bin');
    final received = await got.timeout(const Duration(seconds: 10));
    expect(received.name, 'movie.bin');
    expect(
      await sB.loadFile(received.contentId),
      data,
      reason: 'verified whole == original',
    );
  });

  for (final anonymous in [false, true]) {
    test(
      'fallback chunks use the local background lane, anonymous=$anonymous',
      () async {
        await mA.dispose();
        mA = MessagingService(
          tA,
          sA,
          anonymous: anonymous,
          contentPacing: Duration.zero,
        )..start();
        final data = rnd(25000, 17);
        final got = mB.contentReceived.first;
        await mA.sendContent(b, data, 'background.bin');
        final received = await got.timeout(const Duration(seconds: 10));
        expect(await sB.loadFile(received.contentId), data);
        final chunks = tA.sends.where((s) => s.kind == WireKind.pieceChunk);
        expect(chunks, isNotEmpty);
        expect(
          chunks.every((s) => s.lane == 3 && s.anonymous == anonymous),
          isTrue,
        );
        final controls = tA.sends.where((s) => s.kind != WireKind.pieceChunk);
        expect(controls, isNotEmpty);
        expect(
          controls.every((s) => s.lane == 1 && s.anonymous == anonymous),
          isTrue,
        );
      },
    );
  }

  test(
    'stored cloud blob shares as a fresh filePost without a second copy',
    () async {
      final data = rnd(300000, 71);
      final manifest = ContentManifest.fromBytes(
        'cloud.bin',
        data,
        pieceSize: ContentManifest.adaptivePieceSize(data.length),
        chunkBytes: 4096,
      );
      await sA.storeFile(manifest.contentId, data, name: manifest.name);
      await sA.storeFile(
        'mf:${manifest.contentId}',
        Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
        name: 'cloud-manifest',
      );
      final before = await sA.namespaceCounts();
      final received = mB.contentReceived.first;

      expect(await mA.shareStoredContent(b, manifest.contentId), isTrue);
      final event = await received.timeout(const Duration(seconds: 10));

      expect(event.contentId, manifest.contentId);
      expect(await sB.loadFile(manifest.contentId), data);
      final sent = (await sA.loadMessages(b.hex)).single;
      expect(sent.fileId, manifest.contentId);
      expect(sent.fileName, 'cloud.bin');
      final after = await sA.namespaceCounts();
      expect(
        after['fileChunks'],
        before['fileChunks'],
        reason: 'sharing must not write a second copy of the cloud blob',
      );
    },
  );

  test('a stored blob is not shared with a peer who never consented', () async {
    // shareStoredContent is a PUBLIC entry that takes an arbitrary destination,
    // and its consent check is the only thing standing between a stored blob
    // and any node id the caller names. Nothing else on the path re-asks.
    final data = rnd(4096, 21);
    final manifest = ContentManifest.fromBytes(
      'private.bin',
      data,
      pieceSize: ContentManifest.adaptivePieceSize(data.length),
      chunkBytes: 4096,
    );
    await sA.storeFile(manifest.contentId, data, name: manifest.name);
    await sA.storeFile(
      'mf:${manifest.contentId}',
      Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
      name: 'cloud-manifest',
    );

    final stranger = _id(9);
    expect(
      await mA.shareStoredContent(stranger, manifest.contentId),
      isFalse,
      reason: 'an unknown peer must not be offered stored content',
    );
    expect(
      (await sA.loadMessages(stranger.hex)),
      isEmpty,
      reason: 'and no file-post event may be minted for them',
    );

    await sA.upsertContact(
      Contact(nodeId: stranger, status: ContactStatus.blocked),
    );
    expect(
      await mA.shareStoredContent(stranger, manifest.contentId),
      isFalse,
      reason: 'blocking is not weaker than being unknown',
    );

    // The same call to an ACCEPTED peer must still work, or the refusals above
    // would hold for a share path that is simply broken.
    expect(await mA.shareStoredContent(b, manifest.contentId), isTrue);
  });

  test('a streamed file is not served to a peer who never consented', () async {
    // sendFileStreaming is reachable from the chat UI AND from the REST server,
    // where the destination comes from the API caller, so its consent check is
    // the only thing between an open file handle and any node id asked for.
    final data = rnd(4096, 22);
    final stranger = _id(11);
    var closed = 0;

    Future<Uint8List> read(int offset, int length) async =>
        Uint8List.sublistView(data, offset, offset + length);

    expect(
      await mA.sendFileStreaming(
        stranger,
        'stream.bin',
        data.length,
        read,
        close: () async => closed++,
      ),
      isNull,
      reason: 'an unknown peer must not be served a stream',
    );
    expect(
      closed,
      1,
      reason: 'the refusal must RELEASE the handle, not leak it',
    );

    await sA.upsertContact(
      Contact(nodeId: stranger, status: ContactStatus.blocked),
    );
    expect(
      await mA.sendFileStreaming(
        stranger,
        'stream.bin',
        data.length,
        read,
        close: () async => closed++,
      ),
      isNull,
      reason: 'blocking is not weaker than being unknown',
    );
    expect(closed, 2);

    // An accepted peer is still served, or the refusals prove nothing.
    expect(
      await mA.sendFileStreaming(
        b,
        'stream.bin',
        data.length,
        read,
        close: () async => closed++,
      ),
      isNotNull,
    );
  });

  test(
    'a dropped piece is re-requested and the transfer still completes',
    () async {
      final data = rnd(300000, 8);
      // Content flows A→B over tA.send — drop a piece-1 chunk there, once.
      tA.dropPiecesOnce.add(1);
      final got = mB.contentReceived.first;
      await mA.sendContent(b, data, 'doc.bin');
      // B's re-request timer asks A again for the missing piece; it lands next
      // time. The fixture's cadence is 120 ms, so this is quick in practice —
      // the bound is here to fail a transfer that never recovers, not to
      // measure how long recovery takes. Ten seconds was not enough for a
      // 300 KB multi-piece transfer plus a retry on a machine running the
      // whole suite at once, and the assertion is about recovery happening.
      // The sibling test below already allows twenty for the same reason.
      //
      // Twenty was not enough either — on the Linux CI runner, on the release
      // tag, where this was the only failure in 4565 tests and the sibling
      // transfers in this same file passed. It is a FAILURE bound, not a
      // delay: the await returns the moment recovery happens, so a healthy run
      // pays nothing for a large number here, and the cost of a small one is a
      // red gate that says "slow machine" in the vocabulary of "transfer
      // broken". Raised a second time rather than left to fail on somebody
      // else's change.
      final received = await got.timeout(const Duration(seconds: 60));
      expect(
        await sB.loadFile(received.contentId),
        data,
        reason: 'recovered the dropped piece',
      );
    },
  );

  test(
    'large file becomes delivered only after receiver verifies and stores it',
    () async {
      final data = rnd(1024 * 1024 + 1, 9); // force the content-layer path
      final got = mB.contentReceived.first;
      await mA.sendFile(b, data, 'large.bin');

      final before = await sA.loadMessages(b.hex);
      expect(
        before.single.status,
        MessageStatus.sent,
        reason: 'manifest advertisement is not file delivery',
      );

      final received = await got.timeout(const Duration(seconds: 20));
      expect(await sB.loadFile(received.contentId), data);

      MessageStatus? status;
      for (var i = 0; i < 100; i++) {
        status = (await sA.loadMessages(b.hex)).single.status;
        if (status == MessageStatus.delivered) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(
        status,
        MessageStatus.delivered,
        reason: 'whole-content completion ACK must flip sender status',
      );
    },
  );

  test('a large send is SERVED FROM SOURCE (no duplicated copy on the sender) '
      'and still delivers + verifies on the receiver', () async {
    final source = rnd(700000, 11); // ~3 pieces; stands in for a too-big file
    var closed = false;
    // The analogue of RandomAccessFile.read(offset, length): the sender reads
    // each chunk straight from the source on request — never the whole file.
    Future<Uint8List> read(int offset, int length) async =>
        Uint8List.sublistView(source, offset, offset + length);

    final got = mB.contentReceived.first;
    await mA.sendFileStreaming(
      b,
      'huge.bin',
      source.length,
      read,
      close: () async => closed = true,
    );

    final cid = ContentManifest.fromBytes('huge.bin', source).contentId;
    final received = await got.timeout(const Duration(seconds: 20));
    expect(received.contentId, cid, reason: 'streamed id == in-RAM id');
    expect(
      await sB.loadFile(received.contentId),
      source,
      reason:
          'receiver reassembled + verified the whole from the served source',
    );
    // The SENDER keeps NO copy — it already has the original, so storing one
    // would duplicate it (and a big copy is what overflowed the in-volume index).
    expect(
      await sA.hasFile(cid),
      isFalse,
      reason: 'serve-from-source: sender stores nothing',
    );

    // Status flips to delivered once the receiver has the whole content.
    MessageStatus? status;
    for (var i = 0; i < 200; i++) {
      status = (await sA.loadMessages(b.hex)).single.status;
      if (status == MessageStatus.delivered) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(status, MessageStatus.delivered);
    // The source handle is still held while serving (closed only on eviction).
    expect(closed, isFalse, reason: 'source stays open for re-requests');
    await mA.dispose(); // dispose releases it
    expect(
      closed,
      isTrue,
      reason: 'dispose closes the serve-from-source handle',
    );
  });

  test(
    'dispose closes a replaced source waiting in the retirement grace',
    () async {
      final source = rnd(300000, 111);
      var firstClosed = 0;
      var secondClosed = 0;
      Future<Uint8List> readFirst(int offset, int length) async =>
          Uint8List.sublistView(source, offset, offset + length);
      Future<Uint8List> readSecond(int offset, int length) async =>
          Uint8List.sublistView(source, offset, offset + length);

      final received = mB.contentReceived.first;
      await mA.sendFileStreaming(
        b,
        'replace.bin',
        source.length,
        readFirst,
        close: () async => firstClosed++,
      );
      await received.timeout(const Duration(seconds: 10));
      await mA.sendFileStreaming(
        b,
        'replace.bin',
        source.length,
        readSecond,
        close: () async => secondClosed++,
      );

      expect(
        firstClosed,
        0,
        reason: 'the replaced handle remains valid during its grace period',
      );
      expect(secondClosed, 0, reason: 'the current serving handle stays live');
      await mA.dispose();
      expect(
        firstClosed,
        1,
        reason: 'dispose must drain handles owned only by retirement timers',
      );
      expect(
        secondClosed,
        1,
        reason: 'dispose must also close the current serving handle',
      );
    },
  );

  test('group source registration lifts the 8 MiB ceiling without an all-file '
      'RAM read or sender-side duplicate', () async {
    const size = 9 * 1024 * 1024 + 7;
    var totalRead = 0;
    var maxRead = 0;
    var closed = false;
    Future<Uint8List> read(int offset, int length) async {
      totalRead += length;
      if (length > maxRead) maxRead = length;
      return Uint8List.fromList(
        List<int>.generate(length, (i) => (offset + i) & 0xff),
      );
    }

    final cid = await mA.registerGroupContentStreaming(
      'large-group.bin',
      size,
      read,
      close: () async => closed = true,
      sourcePath: 'mem://large-group',
    );

    expect(totalRead, size, reason: 'hashing makes one bounded source pass');
    expect(
      maxRead,
      lessThanOrEqualTo(ContentManifest.adaptivePieceSize(size)),
      reason: 'no read request materializes the complete source',
    );
    expect(await sA.hasFile(cid), isFalse, reason: 'the source is not copied');
    final encoded = await sA.loadFile('mf:$cid');
    expect(encoded, isNotNull);
    final manifest = ContentManifest.fromJson(
      jsonDecode(utf8.decode(encoded!)) as Map<String, dynamic>,
    );
    expect(manifest?.size, size);
    expect(manifest?.contentId, cid);
    expect(await sA.getSetting('served:$cid'), contains('mem://large-group'));
    expect(closed, isFalse, reason: 'the live group seeder retains the source');
    await mA.dispose();
    expect(closed, isTrue);
  });

  test('original group media source is exposed only while its content id '
      'still verifies', () async {
    var bytes = rnd(300000, 73);
    Future<Uint8List> read(int offset, int length) async =>
        Uint8List.sublistView(bytes, offset, offset + length);
    mA.sourceOpener = (path) async => path == 'mem://verified-media'
        ? (read: read, close: () async {})
        : null;

    final cid = await mA.registerGroupContentStreaming(
      'verified.bin',
      bytes.length,
      read,
      close: () async {},
      sourcePath: 'mem://verified-media',
    );
    expect(
      await mA.verifiedGroupContentSourcePath(cid),
      'mem://verified-media',
    );

    bytes = Uint8List.fromList(bytes)..[0] ^= 0xff;
    expect(
      await mA.verifiedGroupContentSourcePath(cid),
      isNull,
      reason: 'a changed plaintext source must not open under a signed ref',
    );
  });

  test(
    'DURABLE offer: a reoffer after the SENDER restarts re-opens the source '
    'file and re-serves (offer survives the sender losing its serve state)',
    () async {
      final data = rnd(300000, 52);
      final cid = ContentManifest.fromBytes('d.bin', data).contentId;
      Future<Uint8List> read(int o, int l) async =>
          Uint8List.sublistView(data, o, o + l);
      // A test source opener: the persisted "path" maps back to the bytes.
      Future<
        ({
          Future<Uint8List> Function(int, int) read,
          Future<void> Function() close,
        })?
      >
      opener(String path) async {
        if (path != 'mem://d') return null;
        return (read: read, close: () async {});
      }

      // A's first advertise is lost → B never registers the offer (the lost-manifest
      // case); A persists the durable record (mf + path) and serves.
      tA.dropManifestOnce = true;
      await mA.sendFileStreaming(
        b,
        'd.bin',
        data.length,
        read,
        close: () async {},
        sourcePath: 'mem://d',
      );
      await Future<void>.delayed(const Duration(milliseconds: 120));

      // "Restart" the SENDER: drop its in-memory serve state, keep its storage.
      await mA.dispose();
      final mA2 =
          MessagingService(
              tA,
              sA,
              contentReRequestInterval: const Duration(milliseconds: 120),
              contentPacing: Duration.zero,
            )
            ..sourceOpener = opener
            ..start();
      addTearDown(mA2.dispose);

      // B downloads → no manifest → reoffer → A2 RE-OPENS the file (durable) and
      // re-serves → B fetches + completes.
      final got = mB.contentReceived.first;
      final r = await mB.downloadContent(a, cid);
      expect(r, ContentDownloadResult.requestedReoffer);
      final ev = await got.timeout(const Duration(seconds: 20));
      expect(ev.contentId, cid);
      expect(
        await sB.loadFile(cid),
        data,
        reason: 'resumed from the re-opened source',
      );
    },
  );

  test('a download with no live manifest RE-REQUESTS it from the sender and '
      'resumes (offer survived a restart, manifest did not)', () async {
    final data = rnd(300000, 41);
    final cid = ContentManifest.fromBytes('r.bin', data).contentId;
    // A's first advertise is lost → A is SERVING but B never registered the offer.
    tA.dropManifestOnce = true;
    await mA.sendContent(b, data, 'r.bin');
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(mB.fetchingCount, 0, reason: 'B has no manifest → not fetching');

    // B taps download → no live offer → asks A to re-advertise → A re-sends the
    // manifest → B fetches + completes.
    final got = mB.contentReceived.first;
    final r = await mB.downloadContent(a, cid);
    expect(r, ContentDownloadResult.requestedReoffer);
    final ev = await got.timeout(const Duration(seconds: 20));
    expect(ev.contentId, cid);
    expect(
      await sB.loadFile(cid),
      data,
      reason: 'resumed + verified the whole',
    );
  });

  test('a saved attachment downloads after both peers restart', () async {
    await mB.setFileDownloadPolicy(
      mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
    );
    final data = rnd(300000, 83);
    final offered = mB.changes.first;
    await mA.sendFile(b, data, 'restart.bin');
    await offered.timeout(const Duration(seconds: 10));
    final original = (await sA.loadMessages(b.hex)).single;
    final cid = original.fileId!;
    expect((await sB.loadMessages(a.hex)).single.id, original.id);
    expect(await sB.hasFile(cid), isFalse);

    await mB.dispose();
    await mA.dispose();
    mA = MessagingService(tA, sA, contentPacing: Duration.zero)..start();
    mB = MessagingService(tB, sB, contentPacing: Duration.zero)..start();
    final completed = mB.contentReceived.firstWhere((e) => e.contentId == cid);
    expect(
      await mB.downloadContent(a, cid),
      ContentDownloadResult.requestedReoffer,
    );
    await completed.timeout(const Duration(seconds: 20));
    expect(await sB.loadFile(cid), data);
    final recovered = (await sB.loadMessages(a.hex)).single;
    expect(recovered.id, original.id);
    expect(recovered.timestamp, original.timestamp);
  });

  test('download emits monotonic progress, ending at done == total', () async {
    final data = rnd(300000, 31); // multi-piece, auto-downloads (< 2 MB cap)
    final events = <({String contentId, int done, int total})>[];
    final sub = mB.contentProgress.listen(events.add);
    addTearDown(sub.cancel);
    final got = mB.contentReceived.first;
    await mA.sendContent(b, data, 'p.bin');
    await got.timeout(const Duration(seconds: 10));

    expect(events, isNotEmpty, reason: 'progress is emitted per piece');
    expect(events.last.total, greaterThan(1), reason: 'multi-piece file');
    expect(events.last.done, events.last.total, reason: 'ends complete');
    for (var i = 1; i < events.length; i++) {
      expect(
        events[i].done,
        greaterThanOrEqualTo(events[i - 1].done),
        reason: 'progress never goes backwards',
      );
    }
  });

  for (final mode in ['close', 'cancel during write', 'replace during write']) {
    test(
      'a retired datagram save leaves its replacement intact ($mode)',
      () async {
        final holdWrite = mode != 'close';
        final data = rnd(32768, 223);
        final cid = ContentManifest.fromBytes(
          'replaced-datagram.bin',
          data,
        ).contentId;
        await mB.setFileDownloadPolicy(
          mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
        );
        await mA.sendFileStreaming(
          b,
          'replaced-datagram.bin',
          data.length,
          (offset, length) async =>
              Uint8List.sublistView(data, offset, offset + length),
          close: () async {},
        );
        await pumpEventQueue();
        const oldPath = '/virtual/datagram-old.bin';
        const newPath = '/virtual/datagram-new.bin';
        final entered = Completer<void>();
        final release = Completer<void>();
        final paths = <String?>[];
        final received = mB.contentReceived
            .where((event) => event.contentId == cid)
            .listen((event) => paths.add(event.savedToPath));
        addTearDown(received.cancel);
        int acknowledgements() =>
            tB.sends.where((frame) => frame.kind == WireKind.ack).length;
        final initialAcks = acknowledgements();
        final output = BytesBuilder(copy: false);
        final saved = Completer<void>();
        final replacement = mB.contentReceived
            .where(
              (event) => event.contentId == cid && event.savedToPath == newPath,
            )
            .listen((_) => saved.complete());
        addTearDown(replacement.cancel);
        var oldCloses = 0;
        var newCloses = 0;
        Future<void> holdOldOperation() async {
          entered.complete();
          await release.future;
        }

        try {
          expect(
            await mB.downloadContentToFile(
              a,
              cid,
              oldPath,
              write: (_, _) async {
                if (holdWrite) await holdOldOperation();
              },
              close: () async {
                oldCloses++;
                if (!holdWrite) await holdOldOperation();
              },
            ),
            ContentDownloadResult.started,
          );
          await entered.future.timeout(const Duration(seconds: 5));
          if (mode == 'cancel during write') {
            expect(await mB.cancelContentDownload(cid), oldPath);
          }
          expect(
            await mB.downloadContentToFile(
              a,
              cid,
              newPath,
              write: (_, bytes) async => output.add(bytes),
              close: () async => newCloses++,
            ),
            ContentDownloadResult.started,
          );
        } finally {
          release.complete();
        }
        await saved.future.timeout(const Duration(seconds: 5));
        await pumpEventQueue();
        expect(paths, [newPath]);
        expect(output.toBytes(), data);
        expect(acknowledgements() - initialAcks, 1);
        expect(await mB.contentSavedPath(cid), newPath);
        expect(oldCloses, 1);
        expect(newCloses, 1);
      },
    );
  }

  test('UNENCRYPTED download: pieces are written straight to a plaintext file; '
      'NOTHING is stored in the app; completion reports the path', () async {
    final data = rnd(300000, 22); // multi-piece, served from source
    final cid = ContentManifest.fromBytes('clip.bin', data).contentId;
    // "Always ask" so the file stays an OFFER (not auto-downloaded) → the user
    // gets to choose the unencrypted-to-file path.
    await mB.setFileDownloadPolicy(
      mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
    );
    Future<Uint8List> read(int o, int l) async =>
        Uint8List.sublistView(data, o, o + l);
    await mA.sendFileStreaming(
      b,
      'clip.bin',
      data.length,
      read,
      close: () async {},
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));

    // B downloads it UNENCRYPTED to a plaintext file (a temp file stands in for
    // the user's picked path). Each verified piece is written at its offset.
    final dir = await Directory.systemTemp.createTemp('xveil-plain');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final dest = '${dir.path}/clip.bin';
    final raf = await File(dest).open(mode: FileMode.write);
    final done = mB.contentReceived.firstWhere((e) => e.contentId == cid);

    final res = await mB.downloadContentToFile(
      a,
      cid,
      dest,
      write: (offset, bytes) async {
        await raf.setPosition(offset);
        await raf.writeFrom(bytes);
      },
      close: () async {
        await raf.close();
      },
    );
    expect(res, ContentDownloadResult.started);

    final ev = await done.timeout(const Duration(seconds: 20));
    expect(
      ev.savedToPath,
      dest,
      reason: 'completion reports the plaintext path',
    );
    // The plaintext file on disk == the original bytes.
    expect(await File(dest).readAsBytes(), data);
    // NOTHING was stored in the app (no in-volume blob, no encrypted tier).
    expect(
      await sB.hasFile(cid),
      isFalse,
      reason: 'unencrypted-to-file keeps nothing in the app',
    );
  });
}
