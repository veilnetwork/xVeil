import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/document_export.dart';
import 'package:xveil/domain/chat_file_export.dart';
import 'package:xveil/data/serve_source.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/domain/content_manifest.dart';
import 'package:xveil/domain/range_source.dart';

class _UnreadableManifest extends HiddenVolumeStorage {
  _UnreadableManifest(this.id) : super.fromStore(FakeKvLogStore());
  final String id;

  @override
  Future<Uint8List?> loadFile(String fileId, {int? maxBytes}) async =>
      fileId == 'mf:$id' ? null : super.loadFile(fileId, maxBytes: maxBytes);
}

class _HeldDocument implements ExportDocument {
  final abortEntered = Completer<void>();
  final finishEntered = Completer<void>();
  Completer<void>? abortGate, finishGate;
  int writes = 0, aborts = 0, finishes = 0;

  @override
  Future<void> write(List<int> bytes) async {
    writes++;
  }

  @override
  Future<void> finish() async {
    finishes++;
    finishEntered.complete();
    await finishGate?.future;
  }

  @override
  Future<void> abort() async {
    aborts++;
    abortEntered.complete();
    await abortGate?.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(documentExportChannel, null);
  });

  Future<bool> save({
    int size = 17,
    Future<List<int>?> Function(int, int)? read,
    bool Function()? owner,
  }) => exportChatFile(
    name: 'fixture.bin',
    size: size,
    read: read ?? (offset, want) async => List.filled(want, 42),
    stillOurs: owner ?? () => true,
  );

  test(
    'resume uses the original file handle and refuses a replaced path',
    () async {
      final dir = Directory.systemTemp.createTempSync('xveil-plain-resume-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final target = File('${dir.path}/download')..writeAsStringSync('partial');
      final identity = plainDownloadDestinationIdentity(target.path);
      expect(identity, isNotNull);
      final sink = (await veilPlainFileSinkOpener(
        target.path,
        resume: true,
        expectedIdentity: identity,
      ))!;
      try {
        await sink.write(2, Uint8List.fromList('NEW'.codeUnits));
        expect(await sink.read!(0, 7), 'paNEWal'.codeUnits);
        final original = target.renameSync('${dir.path}/moved');
        target.writeAsStringSync('replacement');
        await expectLater(
          sink.write(0, Uint8List(3)),
          throwsA(isA<FileSystemException>()),
        );
        expect(target.readAsStringSync(), 'replacement');
        expect(original.readAsStringSync(), 'paNEWal');
        expect(
          await veilPlainFileSinkOpener(
            target.path,
            resume: true,
            expectedIdentity: identity,
          ),
          isNull,
        );
      } finally {
        await sink.close();
      }
    },
  );

  test(
    'large download reserves a new name and leaves a replacement alone',
    () async {
      final dir = Directory.systemTemp.createTempSync('xveil-plain-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final target = File('${dir.path}/target')..writeAsStringSync('original');
      await expectLater(
        NewPlainDownload.open(target.path),
        throwsA(isA<PathExistsException>()),
      );
      expect(target.readAsStringSync(), 'original');
      expect(await veilPlainFileSinkOpener(target.path), isNull);
      expect(target.readAsStringSync(), 'original');

      final path = '${dir.path}/incoming';
      final download = await NewPlainDownload.open(path);
      addTearDown(download.close);
      await download.write(2, Uint8List.fromList([99]));
      await download.write(0, Uint8List.fromList([97]));
      final moved = File(path).renameSync('${dir.path}/saved');
      final replacement = File(path)..writeAsStringSync('replacement');
      await expectLater(
        download.write(1, Uint8List.fromList([98])),
        throwsA(isA<FileSystemException>().having((e) => e.path, 'path', path)),
      );
      await expectLater(
        download.flush(),
        throwsA(isA<FileSystemException>().having((e) => e.path, 'path', path)),
      );
      await expectLater(
        download.close(),
        throwsA(isA<FileSystemException>().having((e) => e.path, 'path', path)),
      );
      download.discard();
      expect(moved.readAsBytesSync(), [97, 0, 99]);
      expect(replacement.readAsStringSync(), 'replacement');
    },
  );

  test(
    'closing a download joins its in-flight flush on the bound handle',
    () async {
      final dir = Directory.systemTemp.createTempSync('xveil-download-flush-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/target';
      final download = await NewPlainDownload.open(path);
      addTearDown(download.close);
      await download.write(0, Uint8List.fromList([1, 2, 3]));
      final flushed = download.flush();
      await Future.wait([flushed, download.close()]);
      expect(await File(path).readAsBytes(), [1, 2, 3]);
      await expectLater(download.flush(), throwsA(isA<FileSystemException>()));
      await expectLater(
        download.write(0, Uint8List(1)),
        throwsA(isA<FileSystemException>()),
      );
    },
  );

  test(
    'resume waits for the previous worker to release the destination',
    () async {
      final dir = Directory.systemTemp.createTempSync('xveil-download-owner-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/target';
      final download = await NewPlainDownload.open(path);
      addTearDown(download.close);
      await download.write(0, Uint8List.fromList([1, 2, 3]));
      Future<VeilPlainFileResume?> reopen() =>
          veilPlainFileResumeOpener(path, expectedIdentity: download.identity);
      expect(await reopen(), isNull);
      await download.close();
      final resumed = (await reopen())!;
      addTearDown(resumed.sink.close);
      expect(await resumed.sink.read!(0, 3), [1, 2, 3]);
    },
  );

  test(
    'Android large attachment uses picker, bounded writes and awaited close',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final entered = Completer<void>(), release = Completer<void>();
      final actual = BytesBuilder();
      var finished = false;
      messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
        if (call.method == 'open') return {'id': 'opaque'};
        if (call.method == 'write') {
          final bytes = (call.arguments as Map)['bytes'] as Uint8List;
          expect(bytes.length, lessThanOrEqualTo(kDocumentExportChunkBytes));
          actual.add(bytes);
        } else if (call.method == 'finish') {
          entered.complete();
          await release.future;
          finished = true;
        } else {
          fail('unexpected ${call.method}');
        }
        return null;
      });
      final expected = Uint8List.fromList(
        List.generate(4 * 1024 * 1024 + 13, (i) => i % 251),
      );
      var done = false;
      final saving =
          save(
            size: expected.length,
            read: (offset, want) async =>
                Uint8List.sublistView(expected, offset, offset + want),
          ).then((saved) {
            done = true;
            return saved;
          });
      await entered.future;
      expect(done, isFalse);
      expect(actual.takeBytes(), orderedEquals(expected));
      release.complete();
      expect(await saving, isTrue);
      expect(finished, isTrue);
    },
  );

  test('cancelled picker does not read or report saved', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(
      documentExportChannel,
      (_) async => null,
    );
    expect(
      await save(
        read: (_, _) async {
          fail('read after cancel');
        },
      ),
      isFalse,
    );
  });

  test(
    'cancellation aborts an open destination before a held read returns',
    () async {
      final document = _HeldDocument();
      final cancellation = ChatFileExportCancellation();
      final entered = Completer<void>();
      final read = Completer<List<int>?>();
      final saving = exportChatFile(
        name: 'fixture.bin',
        size: 3,
        read: (_, _) {
          entered.complete();
          return read.future;
        },
        stillOurs: () => true,
        cancellation: cancellation,
        pick: (_) async => document,
      );
      final failed = expectLater(
        saving,
        throwsA(isA<DocumentExportException>()),
      );
      await entered.future;
      await cancellation.cancel();
      expect(document.aborts, 1);
      expect(document.writes, 0);
      read.complete([1, 2, 3]);
      await failed;
      expect(document.aborts, 1);
      expect(document.finishes, 0);
    },
  );

  test(
    'cancellation retires a locally opened source while chooser is pending',
    () async {
      final cancellation = ChatFileExportCancellation();
      final picked = Completer<void>();
      final picker = Completer<ExportDocument?>();
      final document = _HeldDocument();
      var reads = 0, closes = 0;
      final source = RangeSource(
        size: 3,
        read: (_, _) async {
          reads++;
          return Uint8List(3);
        },
        close: () async {
          closes++;
        },
      );
      cancellation.ownSource(source);
      final saving = exportChatFile(
        name: 'fixture.bin',
        size: source.size,
        read: source.read,
        stillOurs: () => true,
        cancellation: cancellation,
        pick: (_) {
          picked.complete();
          return picker.future;
        },
      );
      final failed = expectLater(
        saving,
        throwsA(isA<DocumentExportException>()),
      );
      await picked.future;
      await cancellation.cancel();
      expect(closes, 1);
      picker.complete(document);
      await failed;
      await cancellation.closeSource();
      expect(closes, 1);
      expect(reads, 0);
      expect(document.aborts, 1);
      expect(document.finishes, 0);
    },
  );

  test(
    'cancelled finalization cannot report success or duplicate abort',
    () async {
      final cancellation = ChatFileExportCancellation();
      final document = _HeldDocument()..finishGate = Completer<void>();
      final saving = exportChatFile(
        name: 'fixture.bin',
        size: 3,
        read: (_, _) async => [1, 2, 3],
        stillOurs: () => true,
        cancellation: cancellation,
        pick: (_) async => document,
      );
      final failed = expectLater(
        saving,
        throwsA(isA<DocumentExportException>()),
      );
      await document.finishEntered.future;
      await cancellation.cancel();
      expect(document.aborts, 1);
      document.finishGate!.complete();
      await failed;
      expect(document.aborts, 1);
    },
  );

  for (final stage in ['open', 'write', 'finish']) {
    test(
      'provider permission refusal at $stage survives anonymous classification',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        var aborted = false;
        messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
          if (call.method == stage) {
            throw PlatformException(
              code: 'document_export_permission',
              message: 'private/path/private-account',
              details: 'content://private',
            );
          }
          if (call.method == 'open') return {'id': 'opaque'};
          if (call.method == 'abort') aborted = true;
          return null;
        });
        try {
          await save();
          fail('must refuse');
        } on DocumentExportException catch (error) {
          expect(error.permissionDenied, isTrue);
          expect(error.toString(), isNot(contains('private')));
        }
        expect(aborted, stage != 'open');
      },
    );
  }

  test(
    'short read never finishes and aborts the incomplete document',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
        calls.add(call.method);
        return call.method == 'open' ? {'id': 'opaque'} : null;
      });
      await expectLater(
        save(read: (_, _) async => null),
        throwsA(isA<DocumentExportException>()),
      );
      expect(calls, ['open', 'abort']);
    },
  );

  test(
    'switch during picker or source read exports no bytes of either identity',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      for (final duringRead in [false, true]) {
        var owner = true;
        final calls = <String>[];
        messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
          calls.add(call.method);
          if (call.method == 'open') {
            if (!duringRead) owner = false;
            return {'id': 'opaque'};
          }
          return null;
        });
        await expectLater(
          save(
            owner: () => owner,
            read: (_, want) async {
              owner = false;
              return List.filled(want, 42);
            },
          ),
          throwsA(isA<DocumentExportException>()),
        );
        expect(calls, ['open', 'abort']);
      }
    },
  );

  test(
    'full disk and generic provider refusal are not mislabeled permission',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      messenger.setMockMethodCallHandler(documentExportChannel, (_) async {
        throw PlatformException(
          code: 'document_export_open',
          message: 'private',
        );
      });
      await expectLater(
        save(),
        throwsA(
          isA<DocumentExportException>().having(
            (e) => e.permissionDenied,
            'permission',
            isFalse,
          ),
        ),
      );
    },
  );

  test('a late finish cannot report success to another identity', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    var stillOurs = true;
    messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
      if (call.method == 'open') return {'id': 'opaque'};
      if (call.method == 'finish') stillOurs = false;
      return null;
    });
    await expectLater(
      save(owner: () => stillOurs),
      throwsA(
        isA<DocumentExportException>().having((e) => e.stage, 'stage', 'owner'),
      ),
    );
  });

  for (final (mode, succeeds) in [
    ('legacy', true),
    ('unreadable manifest', false),
    ('mismatched manifest', false),
    ('mismatched size', false),
  ]) {
    test(
      'held attachment source layout is checked before the picker ($mode)',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        final bytes = Uint8List.fromList([1, 2, 3]);
        final manifest = ContentManifest.fromBytes('attachment.bin', bytes);
        final id = manifest.contentId;
        final storage = mode == 'unreadable manifest'
            ? _UnreadableManifest(id)
            : HiddenVolumeStorage.fromStore(FakeKvLogStore());
        addTearDown(storage.close);
        await storage.storeFile(
          id,
          mode == 'mismatched size' ? Uint8List(4) : bytes,
        );
        if (mode != 'legacy') {
          final stored = mode == 'mismatched manifest'
              ? ContentManifest.fromBytes('other.bin', bytes)
              : manifest;
          await storage.storeFile(
            'mf:$id',
            utf8.encode(jsonEncode(stored.toJson())),
          );
        }
        final calls = <String>[];
        messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
          calls.add(call.method);
          if (call.method == 'write') {
            expect((call.arguments as Map)['bytes'], bytes);
          }
          return call.method == 'open' ? {'id': 'opaque'} : null;
        });

        final saving = exportStoredChatFile(
          storage: storage,
          fileId: id,
          stillOurs: () => true,
        );
        if (succeeds) {
          expect(await saving, isTrue);
          expect(calls, ['open', 'write', 'finish']);
        } else {
          await expectLater(
            saving,
            throwsA(
              isA<DocumentExportException>().having(
                (e) => e.stage,
                'stage',
                'source-integrity',
              ),
            ),
          );
          expect(calls, isEmpty);
        }
      },
    );
  }
}
