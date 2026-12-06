import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/serve_source.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/kv_log_store.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/content_manifest.dart';
import 'package:xveil/state/messaging.dart';

NodeId _id(int s) => NodeId(Uint8List.fromList(List.filled(32, s)));

/// 1:1 link that counts outgoing pieceRequest frames — so a test can prove the
/// receiver did NOT re-download (issued no piece requests) when it already held
/// the hash-keyed blob.
class _Link implements VeilTransport {
  _Link(this._me);
  final NodeId _me;
  final _in = StreamController<InboundMessage>.broadcast();
  _Link? peer;
  int pieceRequests = 0;
  int offers = 0;

  /// Deliver a hand-built frame as if [from] had sent it (for shapes the real
  /// send path will not produce).
  void inject(NodeId from, Uint8List payload) => _in.add(
    InboundMessage(
      src: from,
      payload: payload,
      provenance: SenderProvenance.sessionPeer,
    ),
  );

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
    switch (WireEnvelope.decode(payload).kind) {
      case WireKind.pieceRequest:
        pieceRequests++;
      case WireKind.contentManifest:
        offers++;
      default:
        break;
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

SpaceOpener _mem() {
  final s = FakeKvLogStore();
  return ({required password, required bool create}) => s;
}

class _AttachmentRecords extends FakeKvLogStore {
  StateError? refusedSource;

  @override
  int commit(List<KvLogOp> ops) {
    final error = refusedSource;
    if (error != null &&
        ops.whereType<PutOp>().any(
          (op) =>
              op.namespace == Ns.settings &&
              utf8.decode(op.key).startsWith('set:served:'),
        )) {
      throw error;
    }
    return super.commit(ops);
  }
}

class _PieceStore extends HiddenVolumeStorage {
  _PieceStore(_AttachmentRecords records)
    : super(({required password, required bool create}) => records);

  bool rejectPiecesAfterFirst = false;
  bool rejectManifest = false;
  StateError? nextContactReadError;
  StateError? outgoingFileError;
  Future<void> Function(String)? beforeFilePresence;
  Future<void> Function(String, int?)? afterFileSize;

  @override
  Future<int?> fileSize(String fileId) async {
    final size = await super.fileSize(fileId);
    await afterFileSize?.call(fileId, size);
    return size;
  }

  @override
  Future<bool> hasFile(String fileId) async {
    await beforeFilePresence?.call(fileId);
    return super.hasFile(fileId);
  }

  @override
  Future<Contact?> getContact(NodeId nodeId) async {
    final error = nextContactReadError;
    nextContactReadError = null;
    if (error != null) throw error;
    return super.getContact(nodeId);
  }

  @override
  Future<Message> appendMessage(Message message) async {
    final error = outgoingFileError;
    if (error != null &&
        message.isFile &&
        message.direction == MessageDirection.outgoing) {
      throw error;
    }
    return super.appendMessage(message);
  }

  @override
  Future<void> storeFile(
    String fileId,
    Uint8List bytes, {
    String? name,
    List<String> retireHints = const [],
  }) async {
    if (rejectManifest && fileId.startsWith(kContentManifestFilePrefix)) {
      throw StateError('Storage rejected the attachment manifest');
    }
    await super.storeFile(fileId, bytes, name: name, retireHints: retireHints);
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
    if (rejectPiecesAfterFirst && pieceIndex > 0) {
      throw StateError('Storage rejected an attachment piece');
    }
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
}

void main() {
  late NodeId a, b;
  late _Link tA, tB;
  late _PieceStore sA;
  late _AttachmentRecords records;
  late HiddenVolumeStorage sB;
  late MessagingService mA, mB;

  setUp(() async {
    a = _id(1);
    b = _id(2);
    tA = _Link(a);
    tB = _Link(b);
    tA.peer = tB;
    tB.peer = tA;
    records = _AttachmentRecords();
    sA = _PieceStore(records);
    sB = HiddenVolumeStorage(_mem());
    await sA.open(password: 'a', createIfMissing: true);
    await sB.open(password: 'b', createIfMissing: true);
    const fast = Duration(milliseconds: 60);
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

  // Poll [s]'s view of the conversation with [peer] until it holds >= [n] file
  // messages (the content path surfaces asynchronously: manifest → pieces).
  Future<List<Message>> waitFiles(
    HiddenVolumeStorage s,
    NodeId peer,
    int n, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final files = (await s.loadMessages(
        peer.hex,
      )).where((m) => m.isFile).toList();
      if (files.length >= n) return files;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    return (await s.loadMessages(peer.hex)).where((m) => m.isFile).toList();
  }

  test('a partial attachment write cannot publish a file message', () async {
    final data = rnd(1024 * 1024 + 1, 21);
    sA.rejectPiecesAfterFirst = true;
    await expectLater(mA.sendFile(b, data, 'story.bin'), throwsStateError);
    expect(await sA.loadMessages(b.hex), isEmpty);
    expect(tA.offers, 0);

    sA.rejectPiecesAfterFirst = false;
    await mA.sendFile(b, data, 'story.bin');
    final outgoing = (await sA.loadMessages(b.hex)).single;
    expect(await sA.hasFile(outgoing.fileId!), isTrue);
    final incoming = (await waitFiles(sB, a, 1)).single;
    expect(incoming.id, outgoing.id);
  });

  test('a partial bare-content write cannot publish an offer', () async {
    final data = rnd(1024 * 1024 + 1, 22);
    sA.rejectPiecesAfterFirst = true;
    await expectLater(mA.sendContent(b, data, 'story.bin'), throwsStateError);
    expect(tA.offers, 0);

    sA.rejectPiecesAfterFirst = false;
    final id = await mA.sendContent(b, data, 'story.bin');
    expect(await sA.hasFile(id), isTrue);
    expect(tA.offers, 1);
  });

  for (final bare in [false, true]) {
    test(
      'a refused attachment manifest prevents publication (bare=$bare)',
      () async {
        final data = rnd(1024 * 1024 + 1, 23);
        const name = 'manifest-unavailable.bin';
        final cid = ContentManifest.fromBytes(
          name,
          data,
          pieceSize: MessagingService.adaptivePieceSize(data.length),
        ).contentId;
        Future<void> send() async {
          if (bare) {
            expect(await mA.sendContent(b, data, name), cid);
          } else {
            await mA.sendFile(b, data, name);
          }
        }

        sA.rejectManifest = true;
        await expectLater(send(), throwsStateError);
        expect(await sA.hasFile(cid), isTrue);
        expect(await sA.loadMessages(b.hex), isEmpty);
        expect(tA.offers, 0);

        sA.rejectManifest = false;
        await send();
        expect(tA.offers, 1);
        final raw = await sA.loadFile('$kContentManifestFilePrefix$cid');
        final stored = ContentManifest.fromJson(
          jsonDecode(utf8.decode(raw!)) as Map<String, dynamic>,
        );
        expect(stored?.contentId, cid);
        if (!bare) {
          expect((await waitFiles(sB, a, 1)).single.fileContentId, cid);
        }
      },
    );
  }

  for (final sourceExists in [true, false]) {
    test(
      'a blob lookup error with a restart source present=$sourceExists',
      () async {
        const name = 'verified-source.bin';
        final data = rnd(40000, 202);
        final dir = await Directory.systemTemp.createTemp(
          'xveil-reoffer-metadata-',
        );
        addTearDown(() => dir.delete(recursive: true));
        final file = await File('${dir.path}/$name').writeAsBytes(data);
        await mB.setFileDownloadPolicy(
          mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
        );
        final cid = (await mA.sendFileStreaming(
          b,
          name,
          data.length,
          (offset, length) async =>
              Uint8List.sublistView(data, offset, offset + length),
          close: () async {},
          sourcePath: file.path,
        ))!;
        await mA.dispose();
        expect(await sA.loadFile('mf:$cid'), isNotNull);
        if (!sourceExists) await file.delete();
        sA.beforeFilePresence = (fileId) async {
          if (fileId == cid) {
            throw FileSystemException('cannot read blob metadata');
          }
        };
        mA = MessagingService(tA, sA, contentPacing: Duration.zero)
          ..sourceOpener = veilSourceOpener
          ..start();

        Future<void> reoffer(String id) => mA.deliverInbound(
          InboundMessage(
            src: b,
            payload: contentReofferEnvelope(cid).withFrameId(id).encode(),
            provenance: SenderProvenance.sessionPeer,
          ),
        );
        Future<InboundMessage> next(WireKind kind) => tB
            .messages()
            .firstWhere(
              (inbound) => WireEnvelope.decode(inbound.payload).kind == kind,
            )
            .timeout(const Duration(seconds: 1));
        var gones = 0;
        final subscription = tB.messages().listen((inbound) {
          if (WireEnvelope.decode(inbound.payload).kind ==
              WireKind.contentGone) {
            gones++;
          }
        });
        addTearDown(subscription.cancel);
        tA.offers = 0;
        if (sourceExists) {
          final offered = expectLater(
            next(WireKind.contentManifest),
            completes,
          );
          await reoffer('reoffer:unreadable-blob');
          await offered;
          final receipt = mB.contentReceived
              .firstWhere((event) => event.contentId == cid)
              .timeout(const Duration(seconds: 4));
          final arrived = expectLater(receipt, completes);
          expect(
            await mB.downloadContent(a, cid),
            ContentDownloadResult.started,
          );
          await arrived;
          expect(await sB.loadFile(cid), data);
          expect(gones, 0);
        } else {
          await reoffer('reoffer:unreadable-blob');
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(gones, 0);
          expect(tA.offers, 0);
          sA.beforeFilePresence = null;
          final gone = expectLater(next(WireKind.contentGone), completes);
          await reoffer('reoffer:confirmed-missing');
          await gone;
          expect(gones, 1);
        }
      },
    );
  }

  test(
    'an interrupted journal write leaves a restartable streamed offer',
    () async {
      const name = 'restartable.bin';
      const path = 'mem://restartable.bin';
      final data = rnd(40000, 32);
      final cid = ContentManifest.fromBytes(name, data).contentId;
      final interrupted = StateError('device journal interrupted');
      final mirrored = <Message>[];
      var closes = 0;
      Future<Uint8List> read(int offset, int length) async =>
          Uint8List.sublistView(data, offset, offset + length);
      mA.onMessageStored = (_, row) async {
        final raw = await sA.getSetting('served:$cid');
        expect(raw, isNotNull);
        final source = jsonDecode(raw!) as Map;
        expect(source['path'], path);
        expect(source['size'], data.length);
        mirrored.add(row);
        throw interrupted;
      };

      await expectLater(
        mA.sendFileStreaming(
          b,
          name,
          data.length,
          read,
          close: () async {
            closes++;
          },
          sourcePath: path,
        ),
        throwsA(same(interrupted)),
      );
      expect(tA.offers, 0);
      expect(closes, 1);
      expect(await sA.loadFile('$kContentManifestFilePrefix$cid'), isNull);
      await mA.dispose();
      mA = MessagingService(tA, sA, contentPacing: Duration.zero)
        ..sourceOpener = (candidate) async {
          expect(candidate, path);
          return (read: read, close: () async {});
        }
        ..onMessageStored = (_, row) {
          mirrored.add(row);
        }
        ..start();
      final received = mB.contentReceived
          .firstWhere((event) => event.contentId == cid)
          .timeout(const Duration(seconds: 4));
      final delivered = expectLater(received, completes);
      await mA.reconcileOnConnect();
      await delivered;
      expect(mirrored.map((row) => row.id).toSet(), hasLength(1));
      expect((await waitFiles(sB, a, 1)).single.id, mirrored.first.id);
      expect(await sB.loadFile(cid), data);
    },
  );

  test(
    'a refused streamed source commit does not leave a file message',
    () async {
      final data = rnd(40000, 33);
      const name = 'refused-source.bin';
      final cid = ContentManifest.fromBytes(name, data).contentId;
      final refusal = StateError('disk refused the source record');
      var closes = 0;
      records.refusedSource = refusal;
      await expectLater(
        mA.sendFileStreaming(
          b,
          name,
          data.length,
          (offset, length) async =>
              Uint8List.sublistView(data, offset, offset + length),
          close: () async {
            closes++;
          },
          sourcePath: 'mem://refused-source.bin',
        ),
        throwsA(same(refusal)),
      );
      expect(closes, 1);
      expect(await sA.getSetting('served:$cid'), isNull);
      expect(await sA.loadMessages(b.hex), isEmpty);
      expect(tA.offers, 0);
    },
  );

  test(
    'a sweep keeps the source of a concurrently published message',
    () async {
      const name = 'concurrent-sweep.bin';
      const path = 'mem://concurrent-sweep.bin';
      final data = rnd(40000, 34);
      final cid = ContentManifest.fromBytes(name, data).contentId;
      await sA.putSetting('served:$cid', 'mem://orphan.bin');
      sA.rejectManifest = true;
      final entered = Completer<void>();
      final release = Completer<void>();
      // The shared collector now looks for even incomplete durable blob
      // descriptors via fileSize, rather than checking complete hasFile.
      // Pause after it has observed the absent descriptor, before deleting
      // the orphaned source it found in the earlier settings snapshot.
      sA.afterFileSize = (fileId, size) async {
        if (fileId != cid || entered.isCompleted) return;
        expect(size, isNull);
        entered.complete();
        await release.future;
      };
      final sweep = sA.sweepSettingsGarbage();
      try {
        await entered.future.timeout(const Duration(seconds: 4));
        expect(
          await mA.sendFileStreaming(
            b,
            name,
            data.length,
            (offset, length) async =>
                Uint8List.sublistView(data, offset, offset + length),
            close: () async {},
            sourcePath: path,
          ),
          cid,
        );
      } finally {
        release.complete();
        await sweep;
      }
      final raw = await sA.getSetting('served:$cid');
      expect(raw, isNotNull);
      expect((jsonDecode(raw!) as Map)['path'], path);
      expect((await sA.loadMessages(b.hex)).single.fileId, cid);
    },
  );

  for (final step in ['contact', 'hash', 'message']) {
    test(
      'a refused streamed send closes its unregistered source ($step)',
      () async {
        final error = StateError('refused $step');
        if (step == 'contact') sA.nextContactReadError = error;
        if (step == 'message') sA.outgoingFileError = error;
        final data = rnd(40000, 27);
        var closes = 0;
        await expectLater(
          mA.sendFileStreaming(
            b,
            'close-after-refusal.bin',
            data.length,
            (offset, length) async {
              if (step == 'hash') throw error;
              return Uint8List.sublistView(data, offset, offset + length);
            },
            close: () async {
              closes++;
              throw StateError('close failed');
            },
            // Keep the message refusal case on the pathless append API.
            sourcePath: step == 'message'
                ? null
                : 'mem://close-after-refusal.bin',
          ),
          throwsA(same(error)),
        );
        expect(closes, 1);
        expect(tA.offers, 0);
      },
    );
  }

  for (final scenario in [
    'intact',
    'changed',
    'changed-on-disk',
    'revoked',
    'legacy-path',
    'legacy-path-with-manifest',
    'legacy-path-reoffer',
  ]) {
    test(
      'a cold file offer retries from its recorded source ($scenario)',
      () async {
        final bytes = rnd(40000, 25);
        var sourceBytes = bytes;
        Future<Uint8List> read(int offset, int length) async =>
            Uint8List.sublistView(sourceBytes, offset, offset + length);
        final File? file;
        if (scenario == 'changed-on-disk') {
          final dir = await Directory.systemTemp.createTemp(
            'xveil-source-retry',
          );
          addTearDown(() => dir.delete(recursive: true));
          file = await File('${dir.path}/cold-file.bin').writeAsBytes(bytes);
        } else {
          file = null;
        }
        final path = file?.path ?? 'mem://cold-file.bin';
        final delegated = scenario == 'revoked';
        var granted = true;
        mA.servedSourceAuthorizer = (_, _) async => granted;
        tA.peer = null; // the original offer never reaches B
        final cid = (await mA.sendFileStreaming(
          b,
          'cold-file.bin',
          bytes.length,
          read,
          close: () async {},
          sourcePath: path,
          sourceRoots: delegated ? ['mem://'] : [],
        ))!;
        final outgoing = (await sA.loadMessages(b.hex)).single;
        expect(tA.offers, 1);
        if (scenario.startsWith('legacy-path')) {
          await sA.putSetting('served:$cid', path);
        }
        if (scenario != 'legacy-path-with-manifest') {
          await sA.deleteStoredFile('$kContentManifestFilePrefix$cid');
        }
        if (scenario == 'legacy-path-reoffer') {
          expect(
            await sA.markMessageStatus(
              b.hex,
              outgoing.id,
              MessageStatus.delivered,
            ),
            isTrue,
          );
        }
        await mA.dispose();

        tA.peer = tB;
        var clock = DateTime.utc(2026, 12, 2);
        var reopens = 0;
        if (scenario == 'changed' || file != null) {
          sourceBytes = rnd(bytes.length, 26);
          await file?.writeAsBytes(sourceBytes);
          await file?.setLastModified(DateTime.utc(2020, 1, 1));
        }
        mA =
            MessagingService(
                tA,
                sA,
                contentPacing: Duration.zero,
                retryNow: () => clock,
              )
              ..servedSourceAuthorizer = (_, _) async {
                return granted;
              }
              ..sourceOpener = (candidate) async {
                expect(candidate, path);
                reopens++;
                if (file != null) return veilSourceOpener(candidate);
                if (delegated) granted = false;
                return (read: read, close: () async {});
              }
              ..start();

        if (scenario == 'changed' || file != null || delegated) {
          await mA.reconcileOnConnect();
          await mA.flushOutbox();
          expect(reopens, 1, reason: 'failed verification is rate limited');
          expect(tA.offers, 1);
          expect(await sB.loadMessages(a.hex), isEmpty);
          expect(await sA.loadFile('$kContentManifestFilePrefix$cid'), isNull);
          if (delegated) return;
          sourceBytes = bytes;
          if (file == null) {
            clock = clock.add(const Duration(seconds: 31));
          } else {
            await file.writeAsBytes(bytes);
            await file.setLastModified(DateTime.utc(2020, 1, 2));
          }
        }

        // The retry must work even when the descriptor still cannot be saved.
        sA.rejectManifest = true;
        final received = mB.contentReceived
            .firstWhere((event) => event.contentId == cid)
            .timeout(const Duration(seconds: 4));
        final delivered = expectLater(received, completes);
        if (scenario == 'legacy-path-reoffer') {
          expect(
            await mB.downloadContent(a, cid),
            ContentDownloadResult.requestedReoffer,
          );
        } else {
          await mA.reconcileOnConnect();
        }
        await delivered;
        expect((await waitFiles(sB, a, 1)).single.id, outgoing.id);
        expect(await sB.loadFile(cid), bytes);
      },
    );
  }

  test('a path-only record with the former 70-piece layout retries', () async {
    const name = 'legacy-layout.bin';
    const path = 'mem://legacy-layout.bin';
    final size = 70 * ContentManifest.defaultPieceSize + 1;
    final bytes = Uint8List(size)..[size - 1] = 37;
    final manifest = ContentManifest.fromBytes(
      name,
      bytes,
      pieceSize: (size + 69) ~/ 70,
    );
    await sA.putSetting('served:${manifest.contentId}', path);
    final outgoing = await sA.appendMessage(
      Message(
        id: 'legacy-file-layout',
        conversationId: b.hex,
        direction: MessageDirection.outgoing,
        body: name,
        status: MessageStatus.sent,
        timestamp: DateTime.now(),
        author: a.hex,
        fileId: manifest.contentId,
        fileName: name,
        fileSize: size,
      ),
    );
    await mA.dispose();
    mA = MessagingService(tA, sA, contentPacing: Duration.zero)
      ..sourceOpener = (candidate) async {
        expect(candidate, path);
        return (
          read: (int offset, int length) async =>
              Uint8List.sublistView(bytes, offset, offset + length),
          close: () async {},
        );
      }
      ..start();
    await mA.reconcileOnConnect();
    final incoming = await waitFiles(
      sB,
      a,
      1,
      timeout: const Duration(seconds: 4),
    );
    expect(incoming.single.id, outgoing.id);
    expect(incoming.single.fileContentId, manifest.contentId);
  });

  // A content offer carries the sender's event slot in the manifest, so that
  // number reaches storage by a route of its own — and takes the same bound as
  // every other sequence off the wire.
  test('a content offer naming a seq past the accepted maximum never surfaces, '
      'while an in-range one does', () async {
    String offer(String id, String msgId, int seq) => jsonEncode({
      'ref': 1,
      'id': id,
      'name': '$msgId.bin',
      'size': 1024,
      'mid': msgId,
      'au': a.hex,
      'sq': seq,
    });

    tB.inject(
      a,
      contentManifestEnvelope(offer('a' * 64, 'offer-in-range', 4)).encode(),
    );
    final good = await waitFiles(sB, a, 1);
    expect(good, hasLength(1), reason: 'sanity: an in-range offer surfaces');
    expect(good.single.id, 'offer-in-range');
    expect(good.single.seq, 4);

    tB.inject(
      a,
      contentManifestEnvelope(
        offer('b' * 64, 'offer-past-max', kMaxWireSeq + 1),
      ).encode(),
    );
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(
      (await sB.loadMessages(a.hex)).where((m) => m.id == 'offer-past-max'),
      isEmpty,
      reason: 'the offer is dropped, not surfaced at a pulled-in-range slot',
    );
  });

  test('A re-send of a CLEARED file surfaces AGAIN as a NEW message — the '
      'per-send msgId is not tombstoned by the old delete (A semantics)', () async {
    final data = rnd(1024 * 1024 + 1, 11); // > 1 MiB → content path
    await mA.sendFile(b, data, 'pic.jpg');
    final first = await waitFiles(sB, a, 1);
    expect(first.length, 1, reason: 'B surfaced the first send');
    final firstId = first.single.id;

    // B clears the conversation — tombstones that file (by its msgId) + scrubs
    // the blob: exactly the user's clear-history scenario that used to suppress
    // every future identical send.
    await mB.clearConversation(a);
    expect(
      (await sB.loadMessages(a.hex)).where((m) => m.isFile),
      isEmpty,
      reason: 'precondition: cleared',
    );

    // A re-sends the SAME bytes. Same contentId (so bytes still dedup/verify),
    // but a FRESH msgId → a new filePost EVENT the old tombstone cannot suppress.
    await mA.sendFile(b, data, 'pic.jpg');
    final second = await waitFiles(sB, a, 1);
    expect(
      second.length,
      1,
      reason: 'the re-sent file surfaces despite the prior clear (A)',
    );
    expect(
      second.single.id,
      isNot(firstId),
      reason: 'a NEW event (fresh msgId), not the resurrected old one',
    );
  });

  test('A re-send when B ALREADY HOLDS the blob surfaces a new message WITHOUT '
      're-downloading (content-hash dedup)', () async {
    final data = rnd(1024 * 1024 + 1, 12); // ~1 MiB <= 2 MiB → auto-downloads
    // The OFFER surfaces immediately; the blob arrives later. Wait for the first
    // send to fully DOWNLOAD (contentReceived) before snapshotting the count.
    final got1 = mB.contentReceived.first;
    await mA.sendFile(b, data, 'pic.jpg');
    await got1.timeout(const Duration(seconds: 20));
    await waitFiles(sB, a, 1);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final reqsAfterFirst = tB.pieceRequests;
    expect(
      reqsAfterFirst,
      greaterThan(0),
      reason: 'the first send genuinely downloaded the pieces',
    );

    // Second send of identical bytes: B already holds the blob (keyed by
    // contentId), so the offer renders downloaded and B issues NO new requests.
    await mA.sendFile(b, data, 'pic.jpg');
    final two = await waitFiles(sB, a, 2);
    expect(two.length, 2, reason: 'a second, distinct file message surfaced');
    expect(
      tB.pieceRequests,
      reqsAfterFirst,
      reason: 'dedup: the second send issued NO new piece requests',
    );
    expect(
      two.map((m) => m.id).toSet().length,
      2,
      reason: 'two distinct events (msgIds)',
    );
    expect(
      two.map((m) => m.fileContentId).toSet(),
      hasLength(1),
      reason: 'both reference the ONE hash-keyed blob (contentId)',
    );
  });

  test('a LARGE file (> auto-download cap) is OFFERED, not auto-fetched, until '
      'the user calls downloadContent (anti-spam / disk control)', () async {
    final data = rnd(3 * 1024 * 1024, 21); // 3 MiB > 2 MiB cap → OFFER
    await mA.sendFile(b, data, 'big.bin');

    // The offer surfaces (metadata) but NOTHING downloads on its own.
    final offered = await waitFiles(sB, a, 1);
    expect(
      offered.single.fileContentId,
      isNotNull,
      reason: 'the offer carries the contentId to fetch',
    );
    expect(
      offered.single.fileSize,
      data.length,
      reason: 'the offer carries the size so the user can decide',
    );
    expect(offered.single.isDownloaded, isFalse, reason: 'no blob yet');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(tB.pieceRequests, 0, reason: 'a large file is NOT auto-downloaded');
    expect(await sB.hasFile(offered.single.fileContentId!), isFalse);

    // The user opts in → it downloads.
    final got = mB.contentReceived.first;
    await mB.downloadContent(a, offered.single.fileContentId!);
    await got.timeout(const Duration(seconds: 30));
    expect(
      tB.pieceRequests,
      greaterThan(0),
      reason: 'the opt-in download issues piece requests',
    );
    expect(
      await sB.hasFile(offered.single.fileContentId!),
      isTrue,
      reason: 'the blob is present after the user-triggered download',
    );
  });
}
