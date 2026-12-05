import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/error_journal.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/serve_source.dart' show NewPlainDownload;
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/kv_log_store.dart';
import 'package:xveil/data/transport/loopback_transport.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/wire_envelope.dart'
    show contentGoneEnvelope, contentManifestEnvelope;
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/content_manifest.dart';
import 'package:xveil/state/messaging.dart';

const registry = 'download-resume.registry.v1';
String cid(int n) => n.toRadixString(16).padLeft(64, '0');
final peer = NodeId(Uint8List(32)..fillRange(0, 32, 0xbb));

class _Offline extends LoopbackTransport {
  int sends = 0;
  @override
  Future<void> send(
    NodeId dst,
    Uint8List payload, {
    bool anonymous = false,
  }) async {
    sends++;
  }
}

class _HeldStorage extends HiddenVolumeStorage {
  _HeldStorage(FakeKvLogStore kv)
    : super(({required password, required bool create}) => kv);
  Completer<void>? entered, release;
  Completer<void>? lookupEntered, lookupRelease;
  Completer<void>? readEntered, readRelease;
  Future<void> Function(String id)? beforePayloadRead;
  Future<void> Function(String id)? beforeHasFile;
  Future<void> Function(String key)? beforeSettingWrite;
  int registryReads = 0;
  Object? readFailure;
  StackTrace? readFailureStack;
  String? refuseNextFile;
  String? refuseFileLookup;
  @override
  Future<void> putSetting(String key, String value) async {
    final before = beforeSettingWrite;
    if (before != null) await before(key);
    await super.putSetting(key, value);
  }

  @override
  Future<Uint8List?> loadFile(String id, {int? maxBytes}) async {
    await beforePayloadRead?.call(id);
    if (id == registry) {
      registryReads++;
      final gate = readRelease;
      if (gate != null) {
        readRelease = null;
        readEntered!.complete();
        await gate.future;
      }
    }
    if (id == registry && readFailure != null) {
      final stack = readFailureStack;
      if (stack != null) Error.throwWithStackTrace(readFailure!, stack);
      throw readFailure!;
    }
    return super.loadFile(id, maxBytes: maxBytes);
  }

  @override
  Future<Uint8List?> readFileRange(String id, int offset, int length) async {
    await beforePayloadRead?.call(id);
    return super.readFileRange(id, offset, length);
  }

  @override
  Future<bool> hasFile(String id) async {
    await beforeHasFile?.call(id);
    if (id == refuseFileLookup) {
      throw const FileSystemException('Cannot inspect the stored copy');
    }
    final gate = lookupRelease;
    if (gate != null) {
      lookupRelease = null;
      lookupEntered!.complete();
      await gate.future;
    }
    return super.hasFile(id);
  }

  @override
  Future<void> storeFile(
    String id,
    Uint8List bytes, {
    String? name,
    List<String> retireHints = const [],
  }) async {
    if (id == refuseNextFile) {
      refuseNextFile = null;
      throw const FileSystemException('Injected manifest write failure');
    }
    if (id == registry && release != null) {
      final gate = release!;
      release = null;
      entered!.complete();
      await gate.future;
    }
    return super.storeFile(id, bytes, name: name, retireHints: retireHints);
  }
}

class _RefusedMetadata extends FakeKvLogStore {
  bool refuse = false;
  @override
  int commit(List<KvLogOp> ops) {
    if (refuse &&
        ops.any(
          (op) =>
              op is PutOp &&
              op.namespace == Ns.settings &&
              utf8.decode(op.key) == 'file:$registry',
        )) {
      throw StateError('secret-cid /private/secret-destination');
    }
    return super.commit(ops);
  }
}

void main() {
  late FakeKvLogStore kv;
  late _HeldStorage s;
  late _Offline transport;
  late MessagingService service;
  setUp(() async {
    kv = _RefusedMetadata();
    s = _HeldStorage(kv);
    await s.open(password: 'fixture', createIfMissing: true);
    await s.upsertContact(
      Contact(nodeId: peer, status: ContactStatus.accepted),
    );
    transport = _Offline();
    service = MessagingService(transport, s, plainFileStream: true);
    errorJournal.clear();
  });
  tearDown(() async {
    s.release?.complete();
    s.lookupRelease?.complete();
    await service.dispose();
    await transport.dispose();
    await s.close();
    errorJournal.clear();
  });
  Future<void> restart() async {
    await service.dispose();
    service = MessagingService(transport, s, plainFileStream: true);
  }

  test(
    'round13: cold resume read releases shutdown without publishing empty queue',
    () async {
      final gate = Completer<void>();
      s.readEntered = Completer<void>();
      s.readRelease = gate;
      final pending = service.pendingAutoResumeContentIds();
      pending.ignore();
      await s.readEntered!.future.timeout(const Duration(seconds: 2));
      final transfer = service.downloadContentToFile(
        peer,
        cid(42),
        '/virtual/audit-file.bin',
        write: (_, _) async => fail('offline fixture supplied bytes'),
        close: () async {},
      );
      transfer.ignore();
      Future<void>? closing;
      try {
        await expectLater(
          transfer.timeout(const Duration(milliseconds: 100)),
          throwsA(isA<TimeoutException>()),
        );
        closing = service.dispose();
        await closing.timeout(const Duration(seconds: 4));
        expect(s.registryReads, 1);
        await expectLater(
          pending.timeout(const Duration(seconds: 1)),
          throwsStateError,
        );
        expect(gate.isCompleted, false);
      } finally {
        gate.complete();
        await pending.then<void>((_) {}, onError: (Object _, StackTrace _) {});
        await transfer.then<void>(
          (_) {},
          onError: (Object _, StackTrace _) {},
        );
        await closing;
      }
    },
  );

  test(
    'round13: an unfinished auto-resume probe does not duplicate underlying reads',
    () async {
      await s.putSetting(
        'pending_downloads',
        jsonEncode([
          {
            'cid': cid(72),
            'mode': 'store',
            'peers': [peer.hex],
            'at': DateTime.now().toIso8601String(),
          },
        ]),
      );
      final gate = Completer<void>(), entered = Completer<void>();
      var reads = 0;
      s.beforeHasFile = (id) async {
        if (id != cid(72)) return;
        reads++;
        if (!entered.isCompleted) entered.complete();
        await gate.future;
      };
      service.downloadResumeStartDelay = Duration.zero;
      service.downloadResumeBackoffBase = const Duration(milliseconds: 30);
      try {
        await runZoned(
          () async {
            service.start();
            await entered.future.timeout(const Duration(seconds: 1));
            for (var i = 0; i < 150 && service.autoResumeTicks < 3; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
            expect(service.autoResumeTicks, greaterThanOrEqualTo(3));
            expect(reads, 1);
          },
          zoneSpecification: ZoneSpecification(
            createTimer: (_, p, z, d, c) => p.createTimer(
              z,
              d == const Duration(seconds: 2)
                  ? const Duration(milliseconds: 40)
                  : d,
              c,
            ),
          ),
        );
      } finally {
        await service.dispose();
        gate.complete();
        await pumpEventQueue();
      }
    },
  );

  for (final blockedSource in [false, true]) {
    test('cold resume asks for a new destination after replacement '
        '(blocked source=$blockedSource)', () async {
      final dir = Directory.systemTemp.createTempSync('xveil-resume-choice-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/destination';
      final target = File(path)..writeAsStringSync('partial');
      final contentId = cid(73);
      await service.downloadContentToFile(
        peer,
        contentId,
        path,
        write: (_, _) async => fail('offline source'),
        close: () async {},
      );
      expect(await service.pendingAutoResumeContentIds(), [contentId]);
      if (blockedSource) {
        await s.upsertContact(
          Contact(nodeId: peer, status: ContactStatus.blocked),
        );
      }
      await restart();
      target.renameSync('${dir.path}/previous');
      target.writeAsStringSync('keep this file');

      service.downloadResumeStartDelay = Duration.zero;
      final choice = service.contentDownloadDestinationNeedsSelection.first;
      service.start();
      expect(await choice.timeout(const Duration(seconds: 5)), contentId);
      expect(await service.pendingAutoResumeContentIds(), isEmpty);
      expect(target.readAsStringSync(), 'keep this file');
    });
  }

  for (final (storedCopy, complete) in [
    (false, true),
    (true, true),
    (false, false),
    (true, false),
  ]) {
    test('read-only destinations recover only complete files '
        '(stored=$storedCopy, complete=$complete)', () async {
      final dir = await Directory.systemTemp.createTemp('xveil-read-only');
      final file = File('${dir.path}/completed.bin');
      addTearDown(() async {
        if (Platform.isWindows && await file.exists()) {
          await Process.run('attrib.exe', ['-R', file.path]);
        }
        await dir.delete(recursive: true);
      });
      final bytes = Uint8List.fromList(List.generate(2048, (i) => i % 251));
      final manifest = ContentManifest.fromBytes(
        'completed.bin',
        bytes,
        pieceSize: 1024,
      );
      final id = manifest.contentId;
      final existing = complete ? bytes : Uint8List.sublistView(bytes, 0, 1024);
      await file.writeAsBytes(existing);
      expect(
        await service.downloadContentToFile(
          peer,
          id,
          file.path,
          write: (_, _) async => fail('the source is offline'),
          close: () async {},
        ),
        ContentDownloadResult.requestedReoffer,
      );
      await s.storeFile(
        'mf:$id',
        Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
      );
      if (storedCopy) await s.storeFile(id, bytes);
      await restart();
      final protect = Platform.isWindows
          ? await Process.run('attrib.exe', ['+R', file.path])
          : await Process.run('chmod', ['400', file.path]);
      expect(protect.exitCode, 0);
      try {
        final writable = await file.open(mode: FileMode.append);
        await writable.close();
        markTestSkipped('This account can still open the fixture for writing');
        return;
      } on FileSystemException {
        // Exercise the real OS refusal rather than simulate a blocked write.
      }

      service.downloadResumeStartDelay = Duration.zero;
      if (complete) {
        final recovered = service.contentReceived.firstWhere(
          (e) => e.contentId == id,
        );
        service.start();
        expect(
          (await recovered.timeout(const Duration(seconds: 5))).savedToPath,
          file.path,
        );
        expect(await service.contentSavedPath(id), file.path);
      } else {
        final denied = service.contentDownloadDestinationAccessDenied.first;
        service.start();
        expect(await denied.timeout(const Duration(seconds: 5)), file.path);
        expect(await service.contentSavedPath(id), isNull);
        expect(await service.pendingAutoResumeContentIds(), [id]);
      }
      expect(await file.readAsBytes(), existing);
    });
  }

  for (final (gone, complete) in [
    (false, true),
    (true, true),
    (false, false),
    (true, false),
  ]) {
    test('cold resume verifies local bytes without an eligible holder '
        '(gone=$gone, complete=$complete)', () async {
      final dir = await Directory.systemTemp.createTemp('xveil-no-holder');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/completed.bin');
      final bytes = Uint8List.fromList(List.generate(2048, (i) => i % 251));
      final manifest = ContentManifest.fromBytes(
        'completed.bin',
        bytes,
        pieceSize: 1024,
      );
      final id = manifest.contentId;
      final existing = complete ? bytes : Uint8List.sublistView(bytes, 0, 1024);
      await file.writeAsBytes(existing);
      expect(
        await service.downloadContentToFile(
          peer,
          id,
          file.path,
          write: (_, _) async => fail('the source is offline'),
          close: () async {},
        ),
        ContentDownloadResult.requestedReoffer,
      );
      await s.storeFile(
        'mf:$id',
        Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
      );
      if (gone) {
        await s.putSetting('gone:$id', DateTime.now().toIso8601String());
      } else {
        await s.upsertContact(
          Contact(nodeId: peer, status: ContactStatus.blocked),
        );
      }
      await restart();

      final sentBeforeStart = transport.sends;
      service.downloadResumeStartDelay = Duration.zero;
      if (complete) {
        final recovered = service.contentReceived.firstWhere(
          (e) => e.contentId == id,
        );
        service.start();
        expect(
          (await recovered.timeout(const Duration(seconds: 5))).savedToPath,
          file.path,
        );
        expect(await service.contentSavedPath(id), file.path);
        await restart();
        expect(await service.pendingAutoResumeContentIds(), isEmpty);
      } else if (gone) {
        final failed = service.contentDownloadFailed.firstWhere(
          (cid) => cid == id,
        );
        service.start();
        await failed.timeout(const Duration(seconds: 5));
        expect(await service.contentSavedPath(id), isNull);
        await restart();
        expect(await service.pendingAutoResumeContentIds(), isEmpty);
      } else {
        final paused = service.contentResumeState.firstWhere(
          (states) => states[id] == ContentResumeState.paused,
        );
        service.start();
        await paused.timeout(const Duration(seconds: 5));
        expect(await service.contentSavedPath(id), isNull);
        expect(await service.pendingAutoResumeContentIds(), [id]);
      }
      expect(await file.readAsBytes(), existing);
      expect(transport.sends, sentBeforeStart);
    });
  }

  for (final refuseLookup in [false, true]) {
    test(
      'cold resume recovers a complete destination with an unusable store copy '
      '(lookup refused: $refuseLookup)',
      () async {
        final bytes = Uint8List.fromList(List.generate(2048, (i) => i % 251));
        final manifest = ContentManifest.fromBytes('complete.bin', bytes);
        final id = manifest.contentId;
        final dir = await Directory.systemTemp.createTemp(
          'xveil-complete-save',
        );
        addTearDown(() => dir.delete(recursive: true));
        final file = await File(
          '${dir.path}/completed.bin',
        ).writeAsBytes(bytes);
        await s.storeFile('mf:$id', utf8.encode(jsonEncode(manifest.toJson())));
        expect(
          await service.downloadContentToFile(
            peer,
            id,
            file.path,
            write: (_, _) async => fail('the source is offline'),
            close: () async {},
          ),
          ContentDownloadResult.requestedReoffer,
        );
        final wrong = Uint8List.fromList(bytes)..[0] ^= 0xff;
        await s.storeFile(id, wrong);
        await s.upsertContact(
          Contact(nodeId: peer, status: ContactStatus.blocked),
        );
        if (refuseLookup) s.refuseFileLookup = id;
        await restart();

        service.downloadResumeStartDelay = Duration.zero;
        final recovered = service.contentReceived.firstWhere(
          (e) => e.contentId == id,
        );
        recovered.ignore();
        final sentBeforeStart = transport.sends;
        service.start();

        expect(
          (await recovered.timeout(const Duration(seconds: 5))).savedToPath,
          file.path,
        );
        expect(await file.readAsBytes(), bytes);
        expect(transport.sends, sentBeforeStart);
        await restart();
        expect(await service.pendingAutoResumeContentIds(), isEmpty);
      },
    );
  }

  for (final (cold, complete, twoSources) in [
    (false, false, false),
    (false, true, false),
    (true, false, false),
    (false, false, true),
  ]) {
    test(
      'source loss settles an external save with a damaged local copy '
      '(cold: $cold, complete: $complete, two sources: $twoSources)',
      () async {
        final bytes = Uint8List.fromList(List.generate(2048, (i) => i % 251));
        final manifest = ContentManifest.fromBytes(
          'gone.bin',
          bytes,
          pieceSize: 1024,
        );
        final id = manifest.contentId;
        final dir = await Directory.systemTemp.createTemp('xveil-damaged-gone');
        addTearDown(() => dir.delete(recursive: true));
        final existing = complete
            ? bytes
            : Uint8List.sublistView(bytes, 0, 1024);
        final file = await File(
          '${dir.path}/selected.bin',
        ).writeAsBytes(existing);
        await s.storeFile(id, Uint8List.fromList(bytes)..[0] ^= 0xff);
        await s.storeFile('mf:$id', utf8.encode(jsonEncode(manifest.toJson())));
        final other = NodeId(Uint8List(32)..fillRange(0, 32, 0xbc));
        if (twoSources) {
          await s.upsertContact(
            Contact(nodeId: other, status: ContactStatus.accepted),
          );
        }
        expect(
          await service.downloadContentToFileFromAny(
            [peer, if (twoSources) other],
            id,
            file.path,
            write: (_, _) async =>
                fail('the stored copy has a bad first piece'),
            close: () async {},
          ),
          ContentDownloadResult.requestedReoffer,
        );
        if (cold) {
          // Crash after persisting GONE but before removing the save request.
          await s.putSetting('gone:$id', DateTime.now().toIso8601String());
          await restart();
          service.downloadResumeStartDelay = Duration.zero;
        } else {
          service.downloadResumeStartDelay = const Duration(hours: 1);
        }
        final settled = complete
            ? service.contentReceived.firstWhere((e) => e.contentId == id)
            : service.contentDownloadFailed.firstWhere((cid) => cid == id);
        settled.ignore();
        await pumpEventQueue();
        final sentBefore = transport.sends;
        service.start();
        Future<void> replyGone(NodeId sender) => service.deliverInbound(
          InboundMessage(
            src: sender,
            payload: contentGoneEnvelope(id).encode(),
            provenance: SenderProvenance.sessionPeer,
          ),
        );
        if (!cold) {
          await replyGone(peer);
          if (twoSources) {
            expect(await service.isContentUnavailable(id), isFalse);
            expect(await service.pendingAutoResumeContentIds(), [id]);
            await replyGone(other);
          }
          expect(
            await service.isContentUnavailable(
              id,
              afterStoredCopyFailure: true,
            ),
            isTrue,
          );
        }
        await settled.timeout(const Duration(seconds: 5));
        expect(await file.readAsBytes(), existing);
        expect(await service.contentSavedPath(id), complete ? file.path : null);
        expect(transport.sends, sentBefore);
        await restart();
        expect(await service.pendingAutoResumeContentIds(), isEmpty);
      },
    );
  }

  test('a live content-gone reply preserves a complete destination', () async {
    final dir = await Directory.systemTemp.createTemp('xveil-live-gone');
    addTearDown(() => dir.delete(recursive: true));
    final bytes = Uint8List.fromList(List.generate(2048, (i) => i % 251));
    final manifest = ContentManifest.fromBytes('already-complete.bin', bytes);
    final id = manifest.contentId;
    final file = await File('${dir.path}/completed.bin').writeAsBytes(bytes);
    await s.appendMessage(
      Message(
        id: 'existing-offer',
        conversationId: peer.hex,
        direction: MessageDirection.incoming,
        body: manifest.name,
        timestamp: DateTime.now(),
        fileContentId: id,
        fileName: manifest.name,
        fileSize: bytes.length,
      ),
    );
    await s.storeFile(
      'mf:$id',
      Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
    );
    expect(
      await service.downloadContentToFile(
        peer,
        id,
        file.path,
        write: (_, _) async => fail('the original file is already complete'),
        close: () async {},
      ),
      ContentDownloadResult.requestedReoffer,
    );

    final saved = service.contentReceived.firstWhere((e) => e.contentId == id);
    saved.ignore();
    final failures = <String>[];
    final failed = service.contentDownloadFailed.listen(failures.add);
    addTearDown(failed.cancel);
    await service.deliverInbound(
      InboundMessage(
        src: peer,
        payload: contentGoneEnvelope(id).encode(),
        provenance: SenderProvenance.sessionPeer,
      ),
    );

    expect(
      (await saved.timeout(const Duration(seconds: 5))).savedToPath,
      file.path,
    );
    expect(failures, isNot(contains(id)));
    await restart();
    expect(await service.pendingAutoResumeContentIds(), isEmpty);
    expect(await service.contentSavedPath(id), file.path);
    expect(await file.readAsBytes(), bytes);
  });

  for (final (blocked, changed, extraByte) in [
    (false, false, false),
    (true, false, false),
    (true, true, false),
    (true, false, true),
  ]) {
    test(
      'cold resume reconstructs a missing manifest '
      '(blocked=$blocked, changed=$changed, extra byte=$extraByte)',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'xveil-missing-manifest',
        );
        addTearDown(() => dir.delete(recursive: true));
        final bytes = Uint8List.fromList(List.generate(32000, (i) => i % 251));
        final manifest = ContentManifest.fromBytes('original-name.bin', bytes);
        final id = manifest.contentId;
        final onDisk = Uint8List(bytes.length + (extraByte ? 1 : 0))
          ..setRange(0, bytes.length, bytes);
        if (changed) onDisk[1024] ^= 0xff;
        final file = await File(
          '${dir.path}/user-selected-name.bin',
        ).writeAsBytes(onDisk);
        await s.appendMessage(
          Message(
            id: 'existing-offer',
            conversationId: peer.hex,
            direction: MessageDirection.incoming,
            body: manifest.name,
            timestamp: DateTime.now(),
            fileContentId: id,
            fileName: manifest.name,
            fileSize: bytes.length,
          ),
        );
        expect(
          await service.downloadContentToFile(
            peer,
            id,
            file.path,
            write: (_, _) async => fail('the source is offline'),
            close: () async {},
          ),
          ContentDownloadResult.requestedReoffer,
        );
        expect(await s.loadFile('mf:$id'), isNull);
        if (blocked) {
          await s.upsertContact(
            Contact(nodeId: peer, status: ContactStatus.blocked),
          );
        }
        await restart();

        final sentBeforeStart = transport.sends;
        service.downloadResumeStartDelay = Duration.zero;
        if (changed || extraByte) {
          final paused = service.contentResumeState.firstWhere(
            (states) => states[id] == ContentResumeState.paused,
          );
          service.start();
          await paused.timeout(const Duration(seconds: 5));
          expect(await service.contentSavedPath(id), isNull);
          expect(await service.pendingAutoResumeContentIds(), [id]);
        } else {
          final saved = service.contentReceived.firstWhere(
            (e) => e.contentId == id,
          );
          service.start();
          expect(
            (await saved.timeout(const Duration(seconds: 5))).savedToPath,
            file.path,
          );
          await restart();
          expect(await service.pendingAutoResumeContentIds(), isEmpty);
          expect(await service.contentSavedPath(id), file.path);
        }
        expect(transport.sends, sentBeforeStart);
        expect(await file.readAsBytes(), onDisk);
      },
    );
  }

  test('a repeated offer retries a refused manifest write', () async {
    final manifest = ContentManifest.fromBytes(
      'retry-manifest.bin',
      Uint8List(32000),
    );
    final id = manifest.contentId;
    expect(
      await service.downloadContent(peer, id),
      ContentDownloadResult.requestedReoffer,
    );
    final frame = InboundMessage(
      src: peer,
      payload: contentManifestEnvelope(jsonEncode(manifest.toJson())).encode(),
      provenance: SenderProvenance.sessionPeer,
    );
    s.refuseNextFile = 'mf:$id';
    await service.deliverInbound(frame);
    await pumpEventQueue();
    expect(s.refuseNextFile, isNull);
    expect(await s.loadFile('mf:$id'), isNull);

    await service.deliverInbound(frame);
    await pumpEventQueue();
    expect(await s.loadFile('mf:$id'), isNotNull);
  });

  test('a completed download no longer points at a replaced file', () async {
    final dir = await Directory.systemTemp.createTemp('xveil-saved-file');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/completed.bin';
    final bytes = Uint8List.fromList([1, 3, 5, 7]);
    final id = ContentManifest.fromBytes('completed.bin', bytes).contentId;
    await s.storeFile(id, bytes);
    final download = await NewPlainDownload.open(path);
    addTearDown(download.close);
    expect(
      await service.downloadContentToFile(
        peer,
        id,
        path,
        write: download.write,
        close: download.close,
        destinationIdentity: download.identity,
      ),
      ContentDownloadResult.started,
    );
    await restart();
    expect(await service.contentSavedPath(id), path);
    expect((await service.verifiedContentSavedFile(id))?.path, path);

    final file = File(path);
    await file.rename('${dir.path}/original.bin');
    final replacement = Uint8List.fromList([7, 5, 3, 1]);
    await file.writeAsBytes(replacement);
    expect(await service.contentSavedPath(id), isNull);
    expect(await service.verifiedContentSavedFile(id), isNull);
    expect(await file.readAsBytes(), replacement);
  });

  for (final fromContainer in [true, false]) {
    test('a destination replaced during finalization is not reported saved '
        '(stored copy=$fromContainer)', () async {
      final dir = Directory.systemTemp.createTempSync('xveil-finish-dest-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/completed.bin');
      final original = File('${dir.path}/original.bin');
      final bytes = Uint8List.fromList([1, 3, 5, 7]);
      final manifest = ContentManifest.fromBytes('completed.bin', bytes);
      final id = manifest.contentId;
      final download = await NewPlainDownload.open(file.path);
      addTearDown(download.close);
      Future<ContentDownloadResult> save() => service.downloadContentToFile(
        peer,
        id,
        file.path,
        write: download.write,
        flush: download.flush,
        close: download.close,
        destinationIdentity: download.identity,
      );
      if (fromContainer) {
        await s.storeFile(id, bytes);
      } else {
        await download.write(0, bytes);
        expect(await save(), ContentDownloadResult.requestedReoffer);
        await s.storeFile(
          'mf:$id',
          Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
        );
        await s.upsertContact(
          Contact(nodeId: peer, status: ContactStatus.blocked),
        );
        await restart();
      }

      final writing = Completer<void>();
      final release = Completer<void>();
      s.beforeSettingWrite = (key) async {
        if (key != (fromContainer ? 'saved:$id' : 'served:$id')) return;
        writing.complete();
        await release.future;
      };
      final outcome = Completer<bool>();
      final saved = service.contentReceived.listen((event) {
        if (event.contentId == id) outcome.complete(true);
      });
      final failed = service.contentDownloadFailed.listen((contentId) {
        if (contentId == id) outcome.complete(false);
      });
      addTearDown(saved.cancel);
      addTearDown(failed.cancel);
      service
        ..downloadResumeStartDelay = Duration.zero
        ..downloadResumeBackoffBase = const Duration(milliseconds: 100);
      final liveChoice = fromContainer
          ? null
          : service.contentDownloadDestinationNeedsSelection.first;
      final saving = fromContainer ? save() : null;
      if (!fromContainer) service.start();
      try {
        await writing.future.timeout(const Duration(seconds: 5));
        file.renameSync(original.path);
        file.writeAsStringSync('keep this replacement');
      } finally {
        s.beforeSettingWrite = null;
        release.complete();
      }
      await saving;
      expect(await outcome.future.timeout(const Duration(seconds: 5)), isFalse);
      expect(await service.contentSavedPath(id), isNull);

      if (liveChoice == null) {
        expect(await service.pendingAutoResumeContentIds(), [id]);
        await restart();
        service.downloadResumeStartDelay = Duration.zero;
        final choice = service.contentDownloadDestinationNeedsSelection.first;
        service.start();
        expect(await choice.timeout(const Duration(seconds: 5)), id);
      } else {
        expect(await liveChoice.timeout(const Duration(seconds: 5)), id);
      }
      expect(file.readAsStringSync(), 'keep this replacement');
      expect(original.readAsBytesSync(), bytes);
    });
  }

  test(
    'opening a legacy saved path checks the original content manifest',
    () async {
      final dir = await Directory.systemTemp.createTemp('xveil-legacy-saved');
      addTearDown(() => dir.delete(recursive: true));
      final bytes = Uint8List.fromList(List.generate(2048, (i) => i % 251));
      final manifest = ContentManifest.fromBytes(
        'legacy.bin',
        bytes,
        pieceSize: 1024,
      );
      final id = manifest.contentId;
      final file = await File('${dir.path}/legacy.bin').writeAsBytes(bytes);
      await s.putSetting('saved:$id', file.path);
      await restart();
      expect(await service.contentSavedPath(id), file.path);
      expect(await service.verifiedContentSavedFile(id), isNull);

      await s.storeFile(
        'mf:$id',
        Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
      );
      expect((await service.verifiedContentSavedFile(id))?.path, file.path);

      final oldId = ContentManifest.fromBytes('legacy.bin', bytes).contentId;
      await s.putSetting('saved:$oldId', file.path);
      expect(
        (await service.verifiedContentSavedFile(
          oldId,
          originalName: 'legacy.bin',
        ))?.path,
        file.path,
      );

      final changed = Uint8List.fromList(bytes)..[1024] = 17;
      await file.writeAsBytes(changed);
      expect(await service.verifiedContentSavedFile(id), isNull);
      expect(
        await service.verifiedContentSavedFile(
          oldId,
          originalName: 'legacy.bin',
        ),
        isNull,
      );
      expect(await file.readAsBytes(), changed);
    },
  );

  for (final (multiple, replaced, cached) in [
    (false, false, false),
    (true, false, false),
    (true, true, false),
    (false, false, true),
    (true, true, true),
  ]) {
    test('a refused download intent only releases its reservation '
        '(multiple=$multiple, replaced=$replaced, cached=$cached)', () async {
      final dir = Directory.systemTemp.createTempSync('xveil-refused-save-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final target = File('${dir.path}/destination');
      final download = await NewPlainDownload.open(target.path);
      final contentId = cid(74);
      final bytes = Uint8List.fromList([1, 2, 3]);
      if (cached) await s.storeFile(contentId, bytes);
      (kv as _RefusedMetadata).refuse = true;

      Future<void> write(int offset, Uint8List bytes) async =>
          fail('the intent was never saved');
      Future<void> close() async {
        await download.close();
        if (replaced) {
          target.renameSync('${dir.path}/original');
          target.writeAsStringSync('keep the replacement');
        }
      }

      final result = multiple
          ? service.downloadContentToFileFromAny(
              [peer],
              contentId,
              target.path,
              destinationIdentity: download.identity,
              write: write,
              close: close,
              discardOnIntentWriteFailure: download.discard,
            )
          : service.downloadContentToFile(
              peer,
              contentId,
              target.path,
              destinationIdentity: download.identity,
              write: write,
              close: close,
              discardOnIntentWriteFailure: download.discard,
            );
      await expectLater(result, throwsStateError);
      expect(await service.pendingAutoResumeContentIds(), isEmpty);
      expect(transport.sends, 0);
      expect(target.existsSync(), replaced);
      if (replaced) {
        expect(target.readAsStringSync(), 'keep the replacement');
      }
      if (cached) expect(await s.loadFile(contentId), bytes);
    });
  }

  test('cancel leaves a replacement at the old path alone', () async {
    final dir = Directory.systemTemp.createTempSync('xveil-resume-cancel-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final target = File('${dir.path}/destination')
      ..writeAsStringSync('partial');
    final contentId = cid(74);
    await service.downloadContentToFile(
      peer,
      contentId,
      target.path,
      write: (_, _) async => fail('offline source'),
      close: () async {},
    );
    target.renameSync('${dir.path}/previous');
    target.writeAsStringSync('keep this file');
    await service.cancelContentDownload(contentId, discardPartial: true);
    expect(target.readAsStringSync(), 'keep this file');
  });

  Future<void> seedResume() => s.putSetting(
    'pending_downloads',
    jsonEncode([
      {
        'cid': cid(72),
        'mode': 'store',
        'peers': [peer.hex],
        'at': DateTime.now().toIso8601String(),
      },
    ]),
  );

  test('a completed download retries retiring its saved request', () async {
    final id = cid(72);
    await seedResume();
    await s.storeFile(id, Uint8List.fromList([1, 2, 3]));
    final refused = kv as _RefusedMetadata;
    refused.refuse = true;
    service
      ..downloadResumeStartDelay = Duration.zero
      ..downloadResumeBackoffBase = const Duration(milliseconds: 50);
    s.entered = Completer<void>();
    final firstWrite = Completer<void>();
    s.release = firstWrite;
    service.start();
    try {
      await s.entered!.future.timeout(const Duration(seconds: 2));
    } finally {
      s.release = null;
      firstWrite.complete();
    }
    await pumpEventQueue();
    expect(await service.contentResumeState.first, isEmpty);
    expect(await service.pendingAutoResumeContentIds(), [id]);

    s.entered = Completer<void>();
    final nextWrite = Completer<void>();
    s.release = nextWrite;
    refused.refuse = false;
    try {
      await s.entered!.future.timeout(const Duration(seconds: 2));
    } finally {
      s.release = null;
      nextWrite.complete();
    }
    await restart();
    expect(await service.pendingAutoResumeContentIds(), isEmpty);
    expect(await s.loadFile(id), [1, 2, 3]);
  });

  test(
    'a delayed completion cannot remove a new request for the same path',
    () async {
      final bytes = Uint8List.fromList([1, 3, 5, 7]);
      final id = ContentManifest.fromBytes('fixture.bin', bytes).contentId;
      const path = '/virtual/same-destination.bin';
      final refused = kv as _RefusedMetadata;
      Future<ContentDownloadResult> save({bool refuseRetirement = false}) =>
          service.downloadContentToFile(
            peer,
            id,
            path,
            write: (_, data) async => expect(data, bytes),
            close: () async {
              if (refuseRetirement) refused.refuse = true;
            },
          );

      expect(await save(), ContentDownloadResult.requestedReoffer);
      await s.storeFile(id, bytes);
      const delay = Duration(seconds: 7);
      service.downloadResumeBackoffBase = delay;
      void Function()? runLateRetry;
      await runZoned(
        () async {
          expect(
            await save(refuseRetirement: true),
            ContentDownloadResult.started,
          );
          await pumpEventQueue();
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (_, parent, zone, duration, callback) {
            final timer = parent.createTimer(zone, duration, callback);
            if (duration == delay) {
              runLateRetry = () {
                timer.cancel();
                zone.run(callback);
              };
            }
            return timer;
          },
        ),
      );
      expect(runLateRetry, isNotNull);
      expect(await service.contentResumeState.first, isEmpty);
      expect(await service.contentSavedPath(id), path);

      refused.refuse = false;
      await s.deleteStoredFile(id);
      expect(await save(), ContentDownloadResult.requestedReoffer);
      runLateRetry!();
      await pumpEventQueue();
      await restart();
      expect(await service.pendingAutoResumeContentIds(), [id]);
    },
  );

  for (final multiple in [false, true]) {
    for (final interrupted in [false, true]) {
      test('export from the container replaces a pending destination '
          '(multiple=$multiple, interrupted=$interrupted)', () async {
        final bytes = Uint8List.fromList([1, 3, 5, 7]);
        final id = ContentManifest.fromBytes('fixture.bin', bytes).contentId;
        final dir = Directory.systemTemp.createTempSync('xveil-export-choice-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final old = File('${dir.path}/old.bin')..writeAsStringSync('partial');
        final target = File('${dir.path}/new.bin');
        expect(
          await service.downloadContentToFile(
            peer,
            id,
            old.path,
            write: (_, _) async => fail('the source is offline'),
            close: () async {},
          ),
          ContentDownloadResult.requestedReoffer,
        );
        await s.storeFile(id, bytes);
        final sink = await NewPlainDownload.open(target.path);
        Future<void> write(int offset, Uint8List data) async {
          if (interrupted) {
            throw const FileSystemException(
              'Destination temporarily unavailable',
            );
          }
          await sink.write(offset, data);
        }

        final result = multiple
            ? await service.downloadContentToFileFromAny(
                [peer],
                id,
                target.path,
                write: write,
                close: sink.close,
              )
            : await service.downloadContentToFile(
                peer,
                id,
                target.path,
                write: write,
                close: sink.close,
              );
        expect(
          result,
          interrupted
              ? ContentDownloadResult.noOffer
              : ContentDownloadResult.started,
        );
        await restart();

        if (interrupted) {
          final entries =
              jsonDecode(utf8.decode((await s.loadFile(registry))!)) as List;
          expect(entries.single['path'], target.path);
          service.downloadResumeStartDelay = Duration.zero;
          final received = service.contentReceived.firstWhere(
            (event) => event.contentId == id,
          );
          service.start();
          expect(
            (await received.timeout(const Duration(seconds: 5))).savedToPath,
            target.path,
          );
          await restart();
        }

        expect(await service.pendingAutoResumeContentIds(), isEmpty);
        expect(await service.contentSavedPath(id), target.path);
        expect(await target.readAsBytes(), bytes);
        expect(await old.readAsString(), 'partial');
      });
    }
  }

  for (final storedManifest in [false, true]) {
    for (final cancelDuringRead in [false, true]) {
      test(
        'a retired stored export cannot publish '
        '(manifest=$storedManifest, cancel during read=$cancelDuringRead)',
        () async {
          final bytes = Uint8List.fromList([1, 3, 5, 7]);
          final manifest = ContentManifest.fromBytes('fixture.bin', bytes);
          final contentId = manifest.contentId;
          await s.storeFile(contentId, bytes);
          if (storedManifest) {
            await s.storeFile(
              'mf:$contentId',
              Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
            );
          }
          final finished = <String?>[];
          final subscription = service.contentReceived.listen(
            (event) => finished.add(event.savedToPath),
          );
          addTearDown(subscription.cancel);
          const oldPath = '/virtual/export-old.bin';
          const newPath = '/virtual/export-new.bin';
          final waiting = Completer<void>();
          final release = Completer<void>();
          var oldWrites = 0;
          var oldCloses = 0;
          if (cancelDuringRead) {
            s.beforePayloadRead = (id) async {
              if (id != contentId) return;
              s.beforePayloadRead = null;
              waiting.complete();
              await release.future;
            };
          }
          final old = service.downloadContentToFile(
            peer,
            contentId,
            oldPath,
            write: (_, _) async => oldWrites++,
            close: () async {
              oldCloses++;
              if (!cancelDuringRead) {
                waiting.complete();
                await release.future;
              }
            },
          );
          try {
            await waiting.future;
            if (cancelDuringRead) {
              expect(await service.cancelContentDownload(contentId), oldPath);
              expect(oldCloses, 1);
            } else {
              expect(
                await service.downloadContentToFileFromAny(
                  [peer],
                  contentId,
                  newPath,
                  write: (offset, data) async {
                    expect(offset, 0);
                    expect(data, bytes);
                  },
                  close: () async {},
                ),
                ContentDownloadResult.started,
              );
            }
          } finally {
            release.complete();
          }
          expect(await old, ContentDownloadResult.noOffer);
          await pumpEventQueue();
          expect(oldWrites, cancelDuringRead ? 0 : 1);
          expect(oldCloses, 1);
          expect(finished, cancelDuringRead ? isEmpty : [newPath]);
          expect(
            await service.contentSavedPath(contentId),
            cancelDuringRead ? isNull : newPath,
          );
        },
      );
    }
  }

  for (final oldPlaintext in [false, true]) {
    test('a replaced reoffer wait cannot fail the new download '
        '(old plaintext=$oldPlaintext)', () async {
      final contentId = cid(98);
      const newPath = '/virtual/reoffer-new.bin';
      const reofferTimeout = Duration(
        milliseconds: int.fromEnvironment(
          'XVEIL_CONTENT_REOFFER_TIMEOUT_MS',
          defaultValue: 20000,
        ),
      );
      final failures = <String>[];
      final subscription = service.contentDownloadFailed.listen(failures.add);
      addTearDown(subscription.cancel);
      void Function()? expireOldWait;
      var oldCloses = 0;
      var newCloses = 0;

      final oldResult = await runZoned(
        () => oldPlaintext
            ? service.downloadContentToFile(
                peer,
                contentId,
                '/virtual/reoffer-old.bin',
                write: (_, _) async => fail('the old sink received content'),
                close: () async => oldCloses++,
              )
            : service.downloadContent(peer, contentId),
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) {
            final timer = parent.createTimer(zone, duration, callback);
            if (duration == reofferTimeout && expireOldWait == null) {
              expireOldWait = () {
                if (!timer.isActive) return;
                timer.cancel();
                zone.run(callback);
              };
            }
            return timer;
          },
        ),
      );
      expect(oldResult, ContentDownloadResult.requestedReoffer);
      expect(expireOldWait, isNotNull);
      expect(oldCloses, 0);

      s.lookupEntered = Completer<void>();
      final gate = Completer<void>();
      s.lookupRelease = gate;
      final replacement = service.downloadContentToFile(
        peer,
        contentId,
        newPath,
        write: (_, _) async => fail('no source supplied content'),
        close: () async => newCloses++,
      );
      try {
        await s.lookupEntered!.future;
        expireOldWait!();
        await pumpEventQueue();
      } finally {
        gate.complete();
      }
      expect(await replacement, ContentDownloadResult.requestedReoffer);
      final cancelledPath = await service.cancelContentDownload(contentId);
      expect(failures, isEmpty);
      expect(cancelledPath, newPath);
      expect(oldCloses, oldPlaintext ? 1 : 0);
      expect(newCloses, 1);
    });
  }

  test(
    'background resume waits for an open container and resumes after unlock',
    () async {
      await seedResume();
      await s.close();
      service.start();
      await pumpEventQueue();
      expect(s.registryReads, 0);
      expect(
        errorJournal.entries.where((e) => e.kind == 'download-resume-read'),
        isEmpty,
      );
      expect(service.autoResumeTicks, 0);

      expect(await s.open(password: 'fixture'), isTrue);
      await service.reconcileOnConnect();
      // Reconnect schedules the existing durable request rather than replacing
      // it with an empty registry sampled while the container was locked.
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      expect(service.autoResumeTicks, greaterThan(0));
      expect(await service.pendingAutoResumeContentIds(), [cid(72)]);
      expect(await s.getSetting('pending_downloads'), isNotNull);
    },
  );

  test(
    'closing the container during a background registry read is not corruption',
    () async {
      await seedResume();
      s.readEntered = Completer<void>();
      final gate = Completer<void>();
      s.readRelease = gate;
      service.start();
      await s.readEntered!.future;
      try {
        await s.close();
      } finally {
        gate.complete();
      }
      await pumpEventQueue();
      expect(
        errorJournal.entries.where((e) => e.kind == 'download-resume-read'),
        isEmpty,
      );
      expect(service.autoResumeTicks, 0);
      expect(await s.open(password: 'fixture'), isTrue);
      expect(await service.pendingAutoResumeContentIds(), [cid(72)]);
    },
  );

  for (final entry in ['store', 'store-any', 'file', 'file-any']) {
    for (final action in ['cancel', 'replace', 'clear']) {
      test('a suspended $entry preparation cannot survive $action', () async {
        const oldPath = '/virtual/preparation-old.bin';
        const newPath = '/virtual/preparation-new.bin';
        final contentId = cid(99);
        var oldCloses = 0;
        var oldWrites = 0;
        s.lookupEntered = Completer<void>();
        final gate = Completer<void>();
        s.lookupRelease = gate;
        Future<ContentDownloadResult> old;
        switch (entry) {
          case 'store':
            old = service.downloadContent(peer, contentId);
          case 'store-any':
            old = service.downloadContentFromAny(const [], contentId);
          case 'file':
            old = service.downloadContentToFile(
              peer,
              contentId,
              oldPath,
              write: (_, _) async {
                oldWrites++;
              },
              close: () async {
                oldCloses++;
              },
            );
          default:
            old = service.downloadContentToFileFromAny(
              const [],
              contentId,
              oldPath,
              write: (_, _) async {
                oldWrites++;
              },
              close: () async {
                oldCloses++;
              },
            );
        }
        await s.lookupEntered!.future;
        try {
          if (action == 'cancel') {
            await service.cancelContentDownload(contentId);
          }
          if (action == 'clear') await service.clearPendingDownloads();
          if (action == 'replace') {
            expect(
              await service.downloadContentToFileFromAny(
                const [],
                contentId,
                newPath,
                write: (_, _) async {},
                close: () async {},
              ),
              ContentDownloadResult.noOffer,
            );
          }
        } finally {
          gate.complete();
        }
        await old;
        final encoded = await s.loadFile(registry);
        final entries = encoded == null
            ? []
            : jsonDecode(utf8.decode(encoded)) as List;
        if (action == 'replace') {
          expect(entries.single['path'], newPath);
          expect(entries.single['mode'], 'file');
        } else {
          expect(entries, isEmpty);
        }
        expect(
          transport.sends,
          0,
          reason: 'the obsolete request must not seek a reoffer',
        );
        expect(oldWrites, 0);
        if (entry.startsWith('file')) expect(oldCloses, 1);
      });
    }
  }

  for (final anySource in [false, true]) {
    for (final closeFails in [false, true]) {
      test(
        'retired ${anySource ? 'swarm' : 'direct'} sink cleanup preserves '
        'a new request to the same path (close failure=$closeFails)',
        () async {
          final contentId = cid(100);
          const path = '/virtual/same-destination.bin';
          s.lookupEntered = Completer<void>();
          final gate = Completer<void>();
          s.lookupRelease = gate;
          var oldCloses = 0;
          Future<void> oldClose() async {
            oldCloses++;
            if (closeFails) throw StateError('private cleanup failure');
          }

          final old = anySource
              ? service.downloadContentToFileFromAny(
                  const [],
                  contentId,
                  path,
                  write: (_, _) async {},
                  close: oldClose,
                )
              : service.downloadContentToFile(
                  peer,
                  contentId,
                  path,
                  write: (_, _) async {},
                  close: oldClose,
                );
          await s.lookupEntered!.future;
          var newCloses = 0;
          expect(
            await service.downloadContentToFile(
              peer,
              contentId,
              path,
              write: (_, _) async {},
              close: () async {
                newCloses++;
              },
            ),
            ContentDownloadResult.requestedReoffer,
          );
          gate.complete();
          expect(await old, ContentDownloadResult.noOffer);
          expect(oldCloses, 1);
          expect(
            newCloses,
            0,
            reason: 'the replacement still owns its pending sink',
          );
          expect(
            await service.cancelContentDownload(contentId),
            path,
            reason: 'stale cleanup cannot erase an identical replacement path',
          );
          expect(newCloses, 1);
        },
      );
    }
  }

  test('no request leaves before its resume intent is committed', () async {
    s.entered = Completer<void>();
    final release = Completer<void>();
    s.release = release;
    var returned = false;
    final request = service.downloadContent(peer, cid(1)).then((r) {
      returned = true;
      return r;
    });
    await s.entered!.future;
    expect(returned, false);
    expect(transport.sends, 0);
    release.complete();
    expect(await request, ContentDownloadResult.requestedReoffer);
    final deadline = DateTime.now().add(const Duration(seconds: 1));
    while (transport.sends == 0 && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(transport.sends, greaterThan(0));
    await restart();
    expect(await service.pendingAutoResumeContentIds(), [cid(1)]);
  });

  test(
    'refused final commit preserves old requests and the next write recovers',
    () async {
      await service.downloadContent(peer, cid(1));
      final before = await s.loadFile(registry);
      final sentBefore = transport.sends;
      (kv as _RefusedMetadata).refuse = true;
      await expectLater(
        service.downloadContent(peer, cid(2)),
        throwsStateError,
      );
      expect(transport.sends, sentBefore);
      expect(await s.loadFile(registry), before);
      expect(await service.pendingAutoResumeContentIds(), [cid(1)]);
      expect(errorJournal.entries.single.kind, 'download-resume-write');
      expect(errorJournal.entries.single.message, isNot(contains('secret')));
      (kv as _RefusedMetadata).refuse = false;
      await service.downloadContent(peer, cid(3));
      await restart();
      expect(
        await service.pendingAutoResumeContentIds(),
        unorderedEquals([cid(1), cid(3)]),
      );
    },
  );

  test(
    'legacy migration and cancellation never restore a retired request',
    () async {
      await s.putSetting(
        'pending_downloads',
        jsonEncode([
          for (var i = 0; i < 3; i++)
            {
              'cid': cid(i),
              'mode': 'store',
              'peers': [
                'bad',
                peer.hex.toUpperCase(),
                '${peer.hex.substring(0, 32)} ${peer.hex.substring(32)}',
                peer.hex,
                7,
              ],
              'at': DateTime.now().toIso8601String(),
            },
        ]),
      );
      expect(await service.pendingAutoResumeContentIds(), hasLength(3));
      await service.cancelContentDownload(cid(0));
      expect(await s.getSetting('pending_downloads'), 'file:v1');
      final saved =
          jsonDecode(utf8.decode((await s.loadFile(registry))!)) as List;
      expect(saved.map((entry) => entry['peers']), [
        [peer.hex],
        [peer.hex],
      ]);
      await restart();
      expect(
        await service.pendingAutoResumeContentIds(),
        unorderedEquals([cid(1), cid(2)]),
      );
      expect(await service.clearPendingDownloads(), 2);
      await restart();
      expect(await service.pendingAutoResumeContentIds(), isEmpty);
    },
  );

  test(
    'cold resume uses the committed queue with a damaged layout marker',
    () async {
      final bytes = Uint8List.fromList(List.generate(2048, (i) => i % 251));
      final manifest = ContentManifest.fromBytes('complete.bin', bytes);
      final id = manifest.contentId;
      await service.downloadContent(peer, id);
      await s.storeFile(id, bytes, name: manifest.name);
      await s.storeFile('mf:$id', utf8.encode(jsonEncode(manifest.toJson())));
      kv.commit([
        PutOp(
          Ns.settings,
          utf8.encode('set:pending_downloads'),
          Uint8List.fromList([0xff]),
        ),
      ]);
      await restart();

      expect(await service.pendingAutoResumeContentIds(), [id]);
      final sentBeforeStart = transport.sends;
      final received = service.contentReceived.firstWhere(
        (e) => e.contentId == id,
      );
      service.downloadResumeStartDelay = Duration.zero;
      service.start();
      await received.timeout(const Duration(seconds: 5));
      expect(transport.sends, sentBeforeStart);

      await restart();
      expect(await service.pendingAutoResumeContentIds(), isEmpty);
      expect(await s.getSetting('pending_downloads'), 'file:v1');
      expect(await s.loadFile(id), bytes);
    },
  );

  for (final missing in [false, true]) {
    test(
      'an unreadable current registry is not replaced by a new request missing=$missing',
      () async {
        await s.putSetting('pending_downloads', 'file:v1');
        if (!missing) {
          await s.storeFile(
            registry,
            Uint8List.fromList(utf8.encode('{broken')),
          );
        }
        final before = await s.loadFile(registry);
        await expectLater(
          service.downloadContent(peer, cid(9)),
          throwsStateError,
        );
        expect(transport.sends, 0);
        expect(await s.loadFile(registry), before);
        final failure = errorJournal.entries.lastWhere(
          (entry) => entry.kind == 'download-resume-read',
        );
        expect(
          failure.type,
          missing ? '_IncompleteDownloadResumeRegistry' : 'FormatException',
        );
        // A transient read failure is not cached as a new empty registry.
        await s.storeFile(registry, Uint8List.fromList(utf8.encode('[]')));
        await service.downloadContent(peer, cid(9));
        await restart();
        expect(await service.pendingAutoResumeContentIds(), [cid(9)]);
      },
    );
  }

  test('resume read keeps errno and drops private exception data', () async {
    await service.downloadContent(peer, cid(1));
    final before = await s.loadFile(registry);
    await restart();
    s.readFailure = const FileSystemException(
      'PRIVATE_SOURCE_BYTES',
      '/private/PRIVATE_DESTINATION',
      OSError('PRIVATE_OS_MESSAGE', 13),
    );
    s.readFailureStack = StackTrace.fromString(
      '#0 fixture (package:xveil/data/storage/hidden_volume_storage.dart:10:2)\n'
      '#1 private (/private/PRIVATE_SOURCE.dart:20:3)',
    );
    final sent = transport.sends;
    await expectLater(service.downloadContent(peer, cid(2)), throwsStateError);
    expect(transport.sends, sent);
    final failure = errorJournal.entries.lastWhere(
      (entry) => entry.kind == 'download-resume-read',
    );
    expect(failure.type, 'FileSystemException');
    expect(failure.numericCode, 13);
    expect(failure.frames, [
      'package:xveil/data/storage/hidden_volume_storage.dart:10:2',
    ]);
    expect(failure.message, isNot(contains('PRIVATE_')));
    expect(jsonEncode(failure.toJson()), isNot(contains('PRIVATE_')));
    s.readFailure = null;
    s.readFailureStack = null;
    expect(await s.loadFile(registry), before);
    await service.downloadContent(peer, cid(3));
    await restart();
    expect(
      await service.pendingAutoResumeContentIds(),
      unorderedEquals([cid(1), cid(3)]),
    );
  });

  for (final transient in [true, false]) {
    test(
      'registry retry follows the storage outcome (transient: $transient)',
      () async {
        final bytes = Uint8List.fromList(utf8.encode('{broken'));
        await s.storeFile(registry, bytes);
        if (transient) {
          s.readFailure = const FileSystemException('Temporarily unavailable');
        }
        const retryDelay = Duration(seconds: 9);
        service.downloadResumeBackoffBase = retryDelay;
        s.readEntered = Completer<void>();
        final release = Completer<void>();
        s.readRelease = release;
        final registered = <Timer>[];

        runZoned(
          service.start,
          zoneSpecification: ZoneSpecification(
            createTimer: (_, parent, zone, delay, callback) {
              final timer = parent.createTimer(zone, delay, callback);
              if (delay == retryDelay) registered.add(timer);
              return timer;
            },
          ),
        );
        try {
          await s.readEntered!.future.timeout(const Duration(seconds: 2));
        } finally {
          release.complete();
        }
        await pumpEventQueue();
        expect(s.registryReads, 1);
        expect(registered, hasLength(transient ? 1 : 0));
        if (transient) {
          expect(registered.single.isActive, isTrue);
          await service.dispose();
          expect(registered.single.isActive, isFalse);
        }
        s.readFailure = null;
        expect(await s.loadFile(registry), bytes);
      },
    );
  }

  for (final samePath in [true, false]) {
    test('old cancellation preserves a replacement download '
        '(same path=$samePath)', () async {
      final contentId = cid(101);
      const oldPath = '/virtual/cancel-old.bin';
      final newPath = samePath ? oldPath : '/virtual/cancel-new.bin';
      final enteredClose = Completer<void>();
      final releaseClose = Completer<void>();
      final cancellations = <String>[];
      final subscription = service.contentDownloadCancelled.listen(
        cancellations.add,
      );
      addTearDown(subscription.cancel);
      var newCloses = 0;
      expect(
        await service.downloadContentToFile(
          peer,
          contentId,
          oldPath,
          write: (_, _) async => fail('no source supplied content'),
          close: () async {
            enteredClose.complete();
            await releaseClose.future;
          },
        ),
        ContentDownloadResult.requestedReoffer,
      );

      final cancellation = service.cancelContentDownload(contentId);
      try {
        await enteredClose.future;
        expect(
          await service.downloadContentToFile(
            peer,
            contentId,
            newPath,
            write: (_, _) async => fail('no source supplied content'),
            close: () async => newCloses++,
          ),
          ContentDownloadResult.requestedReoffer,
        );
      } finally {
        releaseClose.complete();
      }
      final pathToDelete = await cancellation;
      await pumpEventQueue();
      final entries = jsonDecode(utf8.decode((await s.loadFile(registry))!));
      expect(entries, hasLength(1));
      expect(entries.single['path'], newPath);
      expect(pathToDelete, isNull);
      expect(cancellations, isEmpty);
      expect(newCloses, 0);
      await restart();
      expect(await service.pendingAutoResumeContentIds(), [contentId]);
      expect(newCloses, 1);
    });
  }

  test(
    'a refused cancellation stops locally and retries the durable removal',
    () async {
      final id = cid(103);
      final dir = Directory.systemTemp.createTempSync('xveil-delayed-cancel-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final partial = File('${dir.path}/partial.bin')
        ..writeAsStringSync('partial');
      await service.downloadContentToFile(
        peer,
        id,
        partial.path,
        write: (_, _) async => fail('no source supplied content'),
        close: () async {},
      );
      final stopped = service.contentDownloadCancelled.firstWhere(
        (cid) => cid == id,
      );
      (kv as _RefusedMetadata).refuse = true;
      service.downloadResumeBackoffBase = const Duration(milliseconds: 50);

      await expectLater(
        service.cancelContentDownload(id, discardPartial: true),
        throwsStateError,
      );
      expect(await stopped.timeout(const Duration(seconds: 2)), id);
      expect((await service.contentResumeState.first).containsKey(id), isFalse);
      expect(await service.pendingAutoResumeContentIds(), [id]);

      s.entered = Completer<void>();
      final release = Completer<void>();
      s.release = release;
      final durable = s.entered!.future;
      (kv as _RefusedMetadata).refuse = false;
      try {
        await durable.timeout(const Duration(seconds: 2));
      } finally {
        s.release = null;
        release.complete();
      }
      await restart();
      expect(await service.pendingAutoResumeContentIds(), isEmpty);
      expect(partial.readAsStringSync(), 'partial');
    },
  );

  test(
    'a delayed cancellation write cannot remove a new destination',
    () async {
      final id = cid(104);
      const oldPath = '/virtual/refused-cancel-old.bin';
      const newPath = '/virtual/refused-cancel-new.bin';
      Future<ContentDownloadResult> save(String path) =>
          service.downloadContentToFile(
            peer,
            id,
            path,
            write: (_, _) async => fail('no source supplied content'),
            close: () async {},
          );
      expect(await save(oldPath), ContentDownloadResult.requestedReoffer);
      (kv as _RefusedMetadata).refuse = true;
      const retryDelay = Duration(seconds: 7);
      service.downloadResumeBackoffBase = retryDelay;
      Timer? retry;
      void Function()? runLateRetry;
      await expectLater(
        runZoned(
          () => service.cancelContentDownload(id),
          zoneSpecification: ZoneSpecification(
            createTimer: (_, parent, zone, delay, callback) {
              final timer = parent.createTimer(zone, delay, callback);
              if (delay == retryDelay) {
                retry = timer;
                runLateRetry = () => zone.run(callback);
              }
              return timer;
            },
          ),
        ),
        throwsStateError,
      );
      expect(retry?.isActive, isTrue);

      (kv as _RefusedMetadata).refuse = false;
      expect(await save(newPath), ContentDownloadResult.requestedReoffer);
      expect(retry?.isActive, isFalse);
      runLateRetry!();
      await pumpEventQueue();
      await restart();
      final entries = jsonDecode(utf8.decode((await s.loadFile(registry))!));
      expect(entries.single['path'], newPath);
    },
  );

  test(
    'cancel during a held intent write cannot start a late plaintext pull',
    () async {
      s.entered = Completer<void>();
      final release = Completer<void>();
      s.release = release;
      var closes = 0;
      final request = service.downloadContentToFile(
        peer,
        cid(1),
        'fixture-output.bin',
        write: (_, _) async => fail('a cancelled pull wrote to the sink'),
        close: () async => closes++,
      );
      await s.entered!.future;
      final cancel = service.cancelContentDownload(cid(1));
      release.complete();
      expect(await request, ContentDownloadResult.noOffer);
      await cancel;
      expect(transport.sends, 0);
      expect(closes, 1);
      await restart();
      expect(await service.pendingAutoResumeContentIds(), isEmpty);
    },
  );
}
