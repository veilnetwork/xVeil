import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:file_picker/file_picker.dart';
import 'package:file_picker/src/platform/file_picker_method_channel.dart';
import 'package:file_picker/src/platform/file_picker_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xveil/core/document_export.dart';
import 'package:xveil/core/posix_file_facts.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/managed_fs_platform.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/chat_file_export.dart';
import 'package:xveil/domain/content_manifest.dart';
import 'package:xveil/domain/data_transfer.dart';
import 'package:xveil/domain/identity.dart';
import 'package:xveil/state/data_export.dart';
import 'package:xveil/state/data_export_destination.dart';

class _LocalPicker extends FilePickerPlatform {
  _LocalPicker(this.path, {this.directory});
  final String? path;
  final String? directory;
  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    bool lockParentWindow = false,
    String? initialDirectory,
  }) async => directory;
  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async => path;
}

File _existingExport(Directory folder, String name, String contents) {
  final file = File(p.join(folder.path, name));
  if (Platform.isWindows) const ManagedFsPlatform().reserveNewFile(file.path);
  return file..writeAsStringSync(contents);
}

Future<ExportDocument?> _openTestExport(
  String name, {
  bool Function()? stillCurrent,
}) => openExportDocument(
  name,
  stillCurrent: stillCurrent,
  // The actual picker lets users review inherited directory access.
  reviewAccess: Platform.isWindows
      ? (failure) async =>
            failure.aclWarnings.isNotEmpty &&
            failure.aclWarnings.every((warning) => warning.directory)
      : null,
);

class _HeldStorage extends HiddenVolumeStorage {
  _HeldStorage() : super.fromStore(FakeKvLogStore());
  final entered = Completer<void>(), release = Completer<void>();
  int messageReads = 0;
  @override
  Future<List<Message>> loadMessages(String conversationId, {int? limit}) {
    messageReads++;
    return super.loadMessages(conversationId, limit: limit);
  }

  @override
  Future<List<Conversation>> loadConversations() async {
    if (!entered.isCompleted) entered.complete();
    await release.future;
    return super.loadConversations();
  }
}

class _HeldProfileStorage extends HiddenVolumeStorage {
  _HeldProfileStorage() : super.fromStore(FakeKvLogStore());
  final entered = Completer<void>(), release = Completer<void>();
  int settingReads = 0;

  @override
  Future<UserProfile?> loadProfile() async {
    entered.complete();
    await release.future;
    return super.loadProfile();
  }

  @override
  Future<List<String>> settingsKeys() {
    settingReads++;
    return super.settingsKeys();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final originalPicker = FilePickerPlatform.instance;
  const filename = 'fixture.xveilbk';
  final me = NodeId(Uint8List.fromList(List.filled(32, 1)));

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    FilePickerPlatform.instance = originalPicker;
    messenger.setMockMethodCallHandler(documentExportChannel, null);
  });

  Future<DataExporter> exporter({HiddenVolumeStorage? storage}) async {
    final s = storage ?? HiddenVolumeStorage.fromStore(FakeKvLogStore());
    final peer = NodeId(Uint8List.fromList(List.filled(32, 2)));
    await s.upsertContact(
      Contact(nodeId: peer, status: ContactStatus.accepted),
    );
    await s.appendMessage(
      Message(
        id: 'fixture',
        conversationId: peer.hex,
        direction: MessageDirection.outgoing,
        body: 'fixture message',
        timestamp: DateTime.fromMillisecondsSinceEpoch(1000),
        author: me.hex,
      ),
    );
    return DataExporter(storage: s, nodeIdHex: me.hex, syncedSettingKeys: {});
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    test('$platform: path-only pinned picker is a real regression premise', () {
      expect(
        () => MethodChannelFilePicker().saveFile(fileName: filename),
        throwsArgumentError,
      );
    });

    test(
      '$platform: cancelled native picker does not create an export',
      () async {
        debugDefaultTargetPlatformOverride = platform;
        var calls = 0;
        messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
          calls++;
          expect(call.method, 'open');
          return null;
        });
        final report = await exportDataArchive(
          exporter: await exporter(),
          name: filename,
          stillOurs: () => true,
          includeIdentity: false,
          includeFiles: false,
        );
        expect(report, isNull);
        expect(calls, 1);
      },
    );

    test(
      '$platform: real archive streams to provider and decodes after finish',
      () async {
        debugDefaultTargetPlatformOverride = platform;
        final bytes = BytesBuilder();
        var finished = false;
        messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
          if (call.method == 'open') return {'id': 'opaque-token'};
          final args = call.arguments as Map;
          expect(args['id'], 'opaque-token');
          if (call.method == 'write') {
            expect(
              (args['bytes'] as Uint8List).length,
              lessThanOrEqualTo(kDocumentExportChunkBytes),
            );
            bytes.add(args['bytes'] as Uint8List);
          } else if (call.method == 'finish') {
            finished = true;
          } else {
            fail('unexpected provider method ${call.method}');
          }
          return null;
        });
        final report = await exportDataArchive(
          exporter: await exporter(),
          name: filename,
          stillOurs: () => true,
          includeIdentity: false,
          includeFiles: false,
        );
        expect(finished, isTrue);
        expect(report!.bytes, bytes.length);
        final reader = await DataTransferReader.open(
          Stream.value(bytes.takeBytes()),
        );
        final records = await reader.records().toList();
        expect(records, isNotEmpty);
        expect(records.any((r) => r.kind == TransferRecordKind.sync), isTrue);
      },
    );
  }

  test(
    'native writer enforces bounded awaited chunks and refuses concurrent writes',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final entered = Completer<void>(), release = Completer<void>();
      final parts = <Uint8List>[];
      messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
        if (call.method == 'open') return {'id': 'token'};
        if (call.method == 'write') {
          parts.add((call.arguments as Map)['bytes'] as Uint8List);
          if (parts.length == 1) {
            entered.complete();
            await release.future;
          }
        }
        return null;
      });
      final doc = (await openExportDocument(filename))!;
      final input = Uint8List.fromList(
        List.generate(kDocumentExportChunkBytes * 2 + 17, (i) => i % 251),
      );
      final writing = doc.write(input);
      await entered.future;
      expect(parts, hasLength(1));
      await expectLater(
        doc.write([1]),
        throwsA(isA<DocumentExportException>()),
      );
      await expectLater(doc.finish(), throwsA(isA<DocumentExportException>()));
      release.complete();
      await writing;
      expect(parts.map((p) => p.length), [
        kDocumentExportChunkBytes,
        kDocumentExportChunkBytes,
        17,
      ]);
      expect(parts.expand((p) => p).toList(), input);
      await doc.finish();
    },
  );

  for (final failing in ['open', 'write', 'finish']) {
    test(
      'provider $failing failure is anonymous, aborts and never returns success',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        var aborted = 0;
        messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
          if (call.method == 'abort') {
            aborted++;
            return null;
          }
          if (call.method == failing) {
            throw PlatformException(
              code: 'provider_io',
              message: 'content://provider/private-account/very-private-name',
              details: {'key': 'not-for-the-report'},
            );
          }
          if (call.method == 'open') return {'id': 'token'};
          return null;
        });
        Object? observed;
        try {
          await exportDataArchive(
            exporter: await exporter(),
            name: filename,
            stillOurs: () => true,
            includeIdentity: false,
            includeFiles: false,
          );
          fail('a failed provider must not return a completed report');
        } catch (e) {
          observed = e;
        }
        expect(observed, isA<DocumentExportException>());
        expect(observed.toString(), isNot(contains('private-account')));
        expect(observed.toString(), isNot(contains('not-for-the-report')));
        expect(aborted, failing == 'open' ? 0 : 1);
      },
    );
  }

  test(
    'a refused write prevents finishing the partial native document',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final methods = <String>[];
      var writes = 0;
      messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
        methods.add(call.method);
        if (call.method == 'open') return {'id': 'token'};
        if (call.method == 'write' && ++writes == 2) {
          throw PlatformException(code: 'provider_io');
        }
        return null;
      });
      final doc = (await openExportDocument(filename))!;
      await doc.write([1, 2]);
      await expectLater(
        doc.write([3]),
        throwsA(isA<DocumentExportException>()),
      );
      try {
        await expectLater(
          doc.write([4]),
          throwsA(isA<DocumentExportException>()),
        );
        await expectLater(
          doc.finish(),
          throwsA(isA<DocumentExportException>()),
        );
      } finally {
        await doc.abort();
      }
      expect(methods, ['open', 'write', 'write', 'abort']);
    },
  );

  test(
    'a native finish reply cannot turn an aborted export into success',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final entered = Completer<void>();
      final release = Completer<void>();
      messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
        if (call.method == 'open') return {'id': 'token'};
        if (call.method == 'finish') {
          entered.complete();
          await release.future;
        }
        return null;
      });
      final doc = (await openExportDocument(filename))!;
      final finishing = doc.finish();
      final rejected = expectLater(
        finishing,
        throwsA(isA<DocumentExportException>()),
      );
      try {
        await entered.future;
        await doc.abort();
      } finally {
        release.complete();
      }
      await rejected;
    },
  );

  test(
    'lease lost after selection aborts before the first archive byte',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      var ours = true, writes = 0, aborts = 0;
      messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
        if (call.method == 'open') {
          ours = false;
          return {'id': 'token'};
        }
        if (call.method == 'write') writes++;
        if (call.method == 'abort') aborts++;
        return null;
      });
      await expectLater(
        exportDataArchive(
          exporter: await exporter(),
          name: filename,
          stillOurs: () => ours,
          includeIdentity: false,
          includeFiles: false,
        ),
        throwsA(isA<DataExportCancelled>()),
      );
      expect(writes, 0);
      expect(aborts, 1);
    },
  );

  test(
    'lease lost during output stops at the acknowledged block and aborts',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      var ours = true, writes = 0, aborts = 0, finishes = 0;
      messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
        if (call.method == 'open') return {'id': 'token'};
        if (call.method == 'write') {
          writes++;
          ours = false;
        }
        if (call.method == 'abort') aborts++;
        if (call.method == 'finish') finishes++;
        return null;
      });
      await expectLater(
        exportDataArchive(
          exporter: await exporter(),
          name: filename,
          stillOurs: () => ours,
          includeIdentity: false,
          includeFiles: false,
        ),
        throwsA(isA<DataExportCancelled>()),
      );
      expect(writes, 1);
      expect(aborts, 1);
      expect(finishes, 0);
    },
  );

  test(
    'route cancellation closes destination while source read remains blocked',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      var aborts = 0;
      messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
        if (call.method == 'open') return {'id': 'token'};
        if (call.method == 'abort') aborts++;
        return null;
      });
      final source = _HeldStorage();
      final cancellation = DataExportCancellation();
      final future = exportDataArchive(
        exporter: await exporter(storage: source),
        name: filename,
        stillOurs: () => true,
        includeIdentity: false,
        includeFiles: false,
        cancellation: cancellation,
      );
      await source.entered.future;
      await cancellation.cancel();
      expect(
        aborts,
        1,
        reason: 'do not wait for storage to release the native handle',
      );
      final assertion = expectLater(
        future,
        throwsA(isA<DataExportCancelled>()),
      );
      source.release.complete();
      await assertion;
      expect(aborts, 1, reason: 'abort is idempotent');
      expect(source.messageReads, 0, reason: 'stop counting after retirement');
    },
  );

  test(
    'sealed export checks retirement before reading another record',
    () async {
      final source = _HeldProfileStorage();
      final writer = await exporter(storage: source);
      var cancelled = false, writes = 0, steps = 0;
      final result = writer.run(
        sink: (_) async => writes++,
        password: 'fixture',
        includeFiles: false,
        cost: TransferSeal(
          salt: Uint8List(16),
          memoryKib: 1024,
          iterations: 1,
          parallelism: 1,
          chunkBytes: 64 * 1024,
        ),
        checkCurrent: () {
          if (cancelled) throw const DataExportCancelled();
        },
        onProgress: (_, _) => steps++,
      );
      final failed = expectLater(result, throwsA(isA<DataExportCancelled>()));
      await source.entered.future;
      final initialSettingReads = source.settingReads;
      final initialWrites = writes;
      cancelled = true;
      source.release.complete();
      await failed;
      expect(source.settingReads, initialSettingReads);
      expect(writes, initialWrites);
      expect(steps, 0);
    },
  );

  test(
    'a desktop export refuses a substituted staging file before any write',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final dir = Directory.systemTemp.createTempSync('xveil-export-staging-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final target = File('${dir.path}/$filename')..writeAsStringSync('prior');
      final moved = File('${dir.path}/moved');
      final independent = File('${dir.path}/independent')
        ..writeAsStringSync('other document');
      expect(posixChmod(target.path, 0x180), 0);
      expect(posixChmod(independent.path, 0x1a4), 0);
      FilePickerPlatform.instance = _LocalPicker(target.path);
      File? replaced;
      await expectLater(
        IOOverrides.runZoned<Future<void>>(
          () async {
            final doc = (await openExportDocument(filename))!;
            try {
              await doc.write([1, 2, 3]);
              await doc.finish();
            } finally {
              await doc.abort();
            }
          },
          fseGetTypeSync: (path, followLinks) => Zone.root.run(() {
            if (replaced == null &&
                path.startsWith('${dir.path}/.xveil-part-') &&
                File(path).existsSync()) {
              File(path).renameSync(moved.path);
              replaced = independent.renameSync(path);
            }
            return FileSystemEntity.typeSync(path, followLinks: followLinks);
          }),
        ),
        throwsA(
          isA<DocumentExportException>().having(
            (error) => error.stage,
            'stage',
            'destination-changed',
          ),
        ),
      );
      expect(replaced, isNotNull);
      expect(target.readAsStringSync(), 'prior');
      expect(replaced!.readAsStringSync(), 'other document');
      expect(posixLstat(replaced!.path)?.permissions, 0x1a4);
      expect(moved.lengthSync(), 0);
    },
    skip: !Platform.isMacOS && !Platform.isLinux,
  );

  test(
    'an OS refusal shows the selected folder and keeps the existing export',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final dir = Directory.systemTemp.createTempSync('xveil-export-denied-');
      addTearDown(() {
        posixChmod(dir.path, 0x1c0);
        dir.deleteSync(recursive: true);
      });
      final target = File('${dir.path}/$filename')..writeAsStringSync('prior');
      expect(posixChmod(dir.path, 0x140), 0);
      FilePickerPlatform.instance = _LocalPicker(
        target.path,
        directory: dir.path,
      );
      await expectLater(
        openExportDocument(filename),
        throwsA(
          isA<DocumentExportException>()
              .having((error) => error.permissionDenied, 'OS denial', true)
              .having(
                (error) => error.filesystemFailure?.path,
                'path',
                dir.path,
              )
              .having(
                (error) => error.filesystemFailure?.posixError,
                'errno',
                isIn([1, 13]),
              ),
        ),
      );
      expect(target.readAsStringSync(), 'prior');
      expect(dir.listSync().map((entry) => entry.path), [target.path]);
    },
    skip: (!Platform.isMacOS && !Platform.isLinux) || posixEuid() == 0,
  );

  test(
    'a desktop publication refusal reaches the caller with the OS reason',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final dir = Directory.systemTemp.createTempSync(
        'xveil-export-long-name-',
      );
      addTearDown(() => dir.deleteSync(recursive: true));
      final name = 'x' * 1024;
      final target = '${dir.path}/$name';
      final canonicalTarget = '${dir.resolveSymbolicLinksSync()}/$name';
      FilePickerPlatform.instance = _LocalPicker(target);
      final doc = (await openExportDocument(filename))!;
      try {
        await doc.write([1, 2, 3]);
        await expectLater(
          doc.finish(),
          throwsA(
            isA<DocumentExportException>()
                .having((error) => error.stage, 'stage', 'finish')
                .having(
                  (error) => error.filesystemFailure?.path,
                  'destination',
                  canonicalTarget,
                )
                .having(
                  (error) => error.filesystemFailure?.osError?.message,
                  'OS reason',
                  isNotEmpty,
                )
                .having(
                  (error) => error.toString(),
                  'redacted exception',
                  'Document export failed (finish)',
                ),
          ),
        );
      } finally {
        await doc.abort();
      }
      expect(dir.listSync(), isEmpty);
    },
    skip: !Platform.isMacOS && !Platform.isLinux,
  );

  test(
    'desktop abort preserves old target; finished stream replaces it completely',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final dir = await Directory.systemTemp.createTemp('xveil-export-');
      addTearDown(() => dir.delete(recursive: true));
      final target = _existingExport(dir, 'archive.xveilbk', 'existing');
      FilePickerPlatform.instance = _LocalPicker(target.path);
      var doc = (await _openTestExport(filename))!;
      await doc.write([1, 2, 3]);
      expect(await target.readAsString(), 'existing');
      await doc.abort();
      expect(await target.readAsString(), 'existing');
      expect(await dir.list().length, 1);
      doc = (await _openTestExport(filename))!;
      await doc.write([4, 5]);
      await doc.write([6]);
      await doc.finish();
      await doc.abort();
      expect(await target.readAsBytes(), [4, 5, 6]);
      expect(await dir.list().length, 1);
    },
  );
  test('desktop export preserves a destination edited in place', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final dir = Directory.systemTemp.createTempSync('xveil-export-edited-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final target = _existingExport(dir, filename, 'prior');
    if (posixFactsAvailable) expect(posixChmod(target.path, 0x180), 0);
    final initial = posixLstat(target.path);
    FilePickerPlatform.instance = _LocalPicker(target.path);

    final doc = (await _openTestExport(filename))!;
    try {
      await doc.write([1, 2, 3]);
      target.writeAsStringSync('other');
      target.setLastModifiedSync(DateTime(2020));
      if (initial != null) {
        expect(posixLstat(target.path)?.sameObjectAs(initial), isTrue);
      }
      await expectLater(
        doc.finish(),
        throwsA(
          isA<DocumentExportException>()
              .having((error) => error.stage, 'stage', 'destination-changed')
              .having(
                (error) => error.filesystemFailure?.path,
                'selected file',
                target.path,
              ),
        ),
      );
    } finally {
      await doc.abort();
    }
    expect(target.readAsStringSync(), 'other');
    expect(dir.listSync().map((entry) => entry.path), [target.path]);
  });

  test(
    'a corrupt attachment preserves an existing export destination',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final dir = Directory.systemTemp.createTempSync(
        'xveil-export-integrity-',
      );
      addTearDown(() => dir.deleteSync(recursive: true));
      final target = _existingExport(
        dir,
        'attachment.bin',
        'previous document',
      );
      FilePickerPlatform.instance = _LocalPicker(target.path);
      final storage = HiddenVolumeStorage.fromStore(FakeKvLogStore());
      addTearDown(storage.close);
      final bytes = Uint8List.fromList(List.generate(2501, (i) => i % 251));
      final manifest = ContentManifest.fromBytes(
        'attachment.bin',
        bytes,
        pieceSize: 1024,
      );
      final id = manifest.contentId;
      await storage.storeFile(
        'mf:$id',
        utf8.encode(jsonEncode(manifest.toJson())),
      );
      await storage.storeFile(id, Uint8List.fromList(bytes)..[1024] ^= 0xff);

      Future<bool> save() => exportStoredChatFile(
        storage: storage,
        fileId: id,
        stillOurs: () => true,
        pick: _openTestExport,
      );
      await expectLater(
        save(),
        throwsA(
          isA<DocumentExportException>().having(
            (e) => e.stage,
            'stage',
            'source-integrity',
          ),
        ),
      );
      expect(await target.readAsString(), 'previous document');
      expect(dir.listSync().map((entry) => entry.path), [target.path]);

      await storage.storeFile(id, bytes);
      expect(await save(), isTrue);
      expect(await target.readAsBytes(), bytes);
      expect(dir.listSync().map((entry) => entry.path), [target.path]);
    },
  );

  test('a corrupt attachment preserves an existing backup archive', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final dir = Directory.systemTemp.createTempSync('xveil-backup-integrity-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final target = _existingExport(dir, filename, 'previous backup');
    FilePickerPlatform.instance = _LocalPicker(target.path);
    final storage = HiddenVolumeStorage.fromStore(FakeKvLogStore());
    addTearDown(storage.close);
    final bytes = Uint8List.fromList(List.generate(2501, (i) => i % 251));
    final manifest = ContentManifest.fromBytes(
      'attachment.bin',
      bytes,
      pieceSize: 1024,
    );
    final id = manifest.contentId;
    await storage.storeFile(
      '$kContentManifestFilePrefix$id',
      utf8.encode(jsonEncode(manifest.toJson())),
    );
    await storage.storeFile(id, Uint8List.fromList(bytes)..[2048] ^= 0xff);
    final source = await exporter(storage: storage);
    Future<DataExportReport?> save() => exportDataArchive(
      exporter: source,
      name: filename,
      stillOurs: () => true,
      includeIdentity: false,
      includeFiles: true,
      pick: _openTestExport,
    );
    await expectLater(
      save(),
      throwsA(
        isA<DocumentExportException>().having(
          (e) => e.stage,
          'stage',
          'source-integrity',
        ),
      ),
    );
    expect(await target.readAsString(), 'previous backup');
    expect(dir.listSync().map((entry) => entry.path), [target.path]);

    await storage.storeFile(id, bytes);
    expect((await save())?.files, 1);
    final reader = await DataTransferReader.open(target.openRead());
    try {
      final records = await reader.records().toList();
      expect(
        records.singleWhere((record) => record.meta['id'] == id).payload,
        bytes,
      );
    } finally {
      await reader.close();
    }
  });

  test(
    'desktop publication preserves the destination after the owner leaves',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final dir = Directory.systemTemp.createTempSync('xveil-export-owner-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final target = _existingExport(dir, filename, 'prior');
      FilePickerPlatform.instance = _LocalPicker(target.path);
      var current = true;
      final doc = (await _openTestExport(
        filename,
        stillCurrent: () => current,
      ))!;
      try {
        await doc.write([1, 2, 3]);
        current = false;
        await expectLater(
          doc.finish(),
          throwsA(
            isA<DocumentExportException>().having(
              (e) => e.stage,
              'stage',
              'owner',
            ),
          ),
        );
      } finally {
        await doc.abort();
      }
      expect(target.readAsStringSync(), 'prior');
      expect(dir.listSync().map((entry) => entry.path), [target.path]);
    },
  );

  test(
    'replacing a private export preserves its permission mode',
    () async {
      debugDefaultTargetPlatformOverride = Platform.isMacOS
          ? TargetPlatform.macOS
          : TargetPlatform.linux;
      final dir = Directory.systemTemp.createTempSync('xveil-export-policy-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final target = File('${dir.path}/$filename')
        ..writeAsStringSync('original');
      expect(posixChmod(target.path, 0x180), 0);
      FilePickerPlatform.instance = _LocalPicker(target.path);
      final doc = (await openExportDocument(filename))!;
      await doc.write([1, 2, 3]);
      await doc.finish();
      expect(target.readAsBytesSync(), [1, 2, 3]);
      expect(posixLstat(target.path)?.permissions, 0x180);
    },
    skip: !Platform.isMacOS && !Platform.isLinux,
  );

  test(
    'a read grant is reviewed before replacing a desktop export',
    () async {
      debugDefaultTargetPlatformOverride = Platform.isMacOS
          ? TargetPlatform.macOS
          : TargetPlatform.linux;
      final dir = Directory.systemTemp.createTempSync('xveil-export-review-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final target = File('${dir.path}/$filename')
        ..writeAsStringSync('original');
      expect(posixChmod(target.path, 0x1a0), 0);
      FilePickerPlatform.instance = _LocalPicker(target.path);

      final declined = await openExportDocument(
        filename,
        reviewAccess: (failure) async {
          expect(failure.path, target.path);
          expect(failure.aclWarnings.single.canContinue, isTrue);
          return false;
        },
      );
      expect(declined, isNull);
      expect(target.readAsStringSync(), 'original');

      final approved = (await openExportDocument(
        filename,
        reviewAccess: (_) async => true,
      ))!;
      await approved.write([1, 2, 3]);
      await approved.finish();
      expect(posixLstat(target.path)?.permissions, 0x1a0);
      expect(target.readAsBytesSync(), [1, 2, 3]);
    },
    skip: !Platform.isMacOS && !Platform.isLinux,
  );

  test(
    'a new export stages privately under an inherited macOS ACL',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final dir = Directory.systemTemp.createTempSync(
        'xveil-export-inheritance-',
      );
      addTearDown(() => dir.deleteSync(recursive: true));
      final acl = Process.runSync('/bin/chmod', [
        '+a',
        'everyone allow file_inherit,only_inherit,read',
        dir.path,
      ]);
      expect(acl.exitCode, 0, reason: acl.stderr.toString());
      final target = File('${dir.path}/$filename');
      FilePickerPlatform.instance = _LocalPicker(target.path);
      final document = (await openExportDocument(filename))!;
      await document.write([1, 2, 3]);
      await document.finish();
      expect(posixLstat(target.path)?.permissions, 0x180);
      expect(target.readAsBytesSync(), [1, 2, 3]);
    },
    skip: !Platform.isMacOS,
  );

  test(
    'a desktop export describes a write grant while keeping the original',
    () async {
      debugDefaultTargetPlatformOverride = Platform.isMacOS
          ? TargetPlatform.macOS
          : TargetPlatform.linux;
      final dir = Directory.systemTemp.createTempSync(
        'xveil-export-foreign-write-',
      );
      addTearDown(() => dir.deleteSync(recursive: true));
      final target = File('${dir.path}/$filename')
        ..writeAsStringSync('original');
      expect(posixChmod(target.path, 0x1b0), 0);
      FilePickerPlatform.instance = _LocalPicker(target.path);
      await expectLater(
        openExportDocument(filename),
        throwsA(
          isA<DocumentExportException>()
              .having((e) => e.stage, 'stage', 'access-policy')
              .having((e) => e.filesystemFailure?.path, 'path', target.path)
              .having(
                (e) => e.filesystemFailure?.aclWarnings.single.grants,
                'access evidence',
                isNotEmpty,
              ),
        ),
      );
      expect(target.readAsStringSync(), 'original');
    },
    skip: !Platform.isMacOS && !Platform.isLinux,
  );

  test(
    'a file that appears during a new export is kept',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final dir = Directory.systemTemp.createTempSync(
        'xveil-export-collision-',
      );
      addTearDown(() => dir.deleteSync(recursive: true));
      final target = File('${dir.path}/$filename');
      FilePickerPlatform.instance = _LocalPicker(target.path);
      final doc = (await openExportDocument(filename))!;
      await doc.write([1, 2, 3]);
      target.writeAsStringSync('another file');
      await expectLater(
        doc.finish(),
        throwsA(
          isA<DocumentExportException>().having(
            (failure) => failure.stage,
            'refusal',
            'destination-changed',
          ),
        ),
      );
      await doc.abort();
      expect(target.readAsStringSync(), 'another file');
      expect(dir.listSync(), hasLength(1));
    },
    skip: !Platform.isMacOS && !Platform.isLinux,
  );

  test(
    'native provider permission and incomplete output survive together',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
        throw PlatformException(
          code: 'document_export_permission',
          details: 'partial_may_remain',
        );
      });
      await expectLater(
        openExportDocument(filename),
        throwsA(
          isA<DocumentExportException>()
              .having((e) => e.permissionDenied, 'denied', true)
              .having(
                (e) => e.partialMayRemain,
                'possible partial output',
                true,
              ),
        ),
      );
    },
  );

  test(
    'desktop export describes an OS refusal to remove its partial output',
    () async {
      if (posixEuid() == 0) return;
      debugDefaultTargetPlatformOverride = Platform.isMacOS
          ? TargetPlatform.macOS
          : TargetPlatform.linux;
      final dir = Directory.systemTemp.createTempSync('xveil-export-cleanup-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final target = File('${dir.path}/$filename')..writeAsStringSync('prior');
      FilePickerPlatform.instance = _LocalPicker(target.path);
      final document = (await openExportDocument(filename))!;
      await document.write([1, 2, 3]);
      try {
        expect(posixChmod(dir.path, 0x140), 0);
        final failure = await abortFailedDocument(
          document,
          const DocumentExportException('source-integrity'),
        );
        expect(
          failure,
          isA<DocumentExportException>()
              .having(
                (error) => error.stage,
                'source error',
                'source-integrity',
              )
              .having((error) => error.partialMayRemain, 'partial output', true)
              .having(
                (error) => error.filesystemFailure?.accessDenied,
                'cleanup access',
                true,
              )
              .having(
                (error) => error.filesystemFailure?.path,
                'cleanup folder',
                dir.path,
              ),
        );
        expect(target.readAsStringSync(), 'prior');
      } finally {
        posixChmod(dir.path, 0x1c0);
      }
    },
    skip: !Platform.isMacOS && !Platform.isLinux,
  );

  test('desktop export preserves a staged file edited before finish', () async {
    debugDefaultTargetPlatformOverride = Platform.isMacOS
        ? TargetPlatform.macOS
        : TargetPlatform.linux;
    final dir = Directory.systemTemp.createTempSync('xveil-export-edited-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final target = _existingExport(dir, filename, 'prior');
    FilePickerPlatform.instance = _LocalPicker(target.path);
    final document = (await _openTestExport(filename))!;
    await document.write([1, 2, 3]);
    final staged = dir.listSync().whereType<File>().singleWhere(
      (file) => file.path != target.path,
    );
    staged.writeAsBytesSync([4, 5, 6]);
    staged.setLastModifiedSync(DateTime.utc(2020));

    Object? observed;
    try {
      await document.finish();
    } catch (error) {
      observed = await abortFailedDocument(document, error);
    }
    expect(
      observed,
      isA<DocumentExportException>()
          .having((error) => error.stage, 'stage', 'destination-changed')
          .having((error) => error.partialMayRemain, 'partial output', true),
    );
    expect(target.readAsStringSync(), 'prior');
    expect(staged.readAsBytesSync(), [4, 5, 6]);
  });

  test(
    'iOS preserves the changed destination and partial output reason',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
        if (call.method == 'open') return {'id': 'opaque'};
        if (call.method == 'finish') {
          throw PlatformException(
            code: 'document_export_destination-changed',
            details: 'partial_may_remain',
          );
        }
        return null;
      });
      final doc = (await openExportDocument(filename))!;
      await doc.write([1, 2, 3]);
      await expectLater(
        doc.finish(),
        throwsA(
          isA<DocumentExportException>()
              .having((error) => error.stage, 'stage', 'destination-changed')
              .having(
                (error) => error.partialMayRemain,
                'partial output',
                true,
              ),
        ),
      );
      await doc.abort();
    },
  );

  test(
    'a file-only grant preserves the old target and asks for a writable folder',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final workspace = await Directory.systemTemp.createTemp(
        'xveil-file-only-grant-',
      );
      final restricted = Directory('${workspace.path}/restricted')
        ..createSync();
      final writable = Directory('${workspace.path}/writable')..createSync();
      final target = File('${restricted.path}/archive.xveilbk')
        ..writeAsStringSync('original');
      addTearDown(() {
        posixChmod(restricted.path, 0x1c0);
        workspace.deleteSync(recursive: true);
      });
      if (posixEuid() == 0) return;
      expect(posixChmod(restricted.path, 0x140), 0); // 0500
      FilePickerPlatform.instance = _LocalPicker(target.path);
      expect(await openExportDocument(filename), isNull);
      expect(target.readAsStringSync(), 'original');

      FilePickerPlatform.instance = _LocalPicker(
        target.path,
        directory: writable.path,
      );
      final document = (await openExportDocument(filename))!;
      await document.write([1, 2, 3]);
      await document.finish();
      expect(target.readAsStringSync(), 'original');
      expect(File('${writable.path}/archive.xveilbk').readAsBytesSync(), [
        1,
        2,
        3,
      ]);
    },
    skip: !Platform.isMacOS,
  );
}
