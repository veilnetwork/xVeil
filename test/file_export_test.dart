import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xveil/core/document_export.dart';
import 'package:xveil/core/posix_file_facts.dart';
import 'package:xveil/domain/chat_file_export.dart';
import 'package:xveil/domain/content_manifest.dart';
import 'package:xveil/domain/file_export.dart';
import 'package:xveil/domain/file_names.dart';

/// Copying something out of the encrypted volume and into an ordinary file.
///
/// The file that ends up outside is the whole point and the whole risk. Three
/// paths did this with slightly different endings, and each got one of them
/// wrong: one truncated whatever was already there, one left a half-written
/// document behind when the copy stopped, one deleted the leftovers for a
/// short read but not for an exception.
void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('xveil-export');
    addTearDown(() => dir.deleteSync(recursive: true));
  });

  File target([String name = 'out.bin']) => File(p.join(dir.path, name));

  Future<List<int>?> Function(int, int) source(int total, {int? stopAt}) {
    return (offset, want) async {
      if (stopAt != null && offset >= stopAt) return null;
      final end = offset + want > total ? total : offset + want;
      return Uint8List.fromList(List.filled(end - offset, 7));
    };
  }

  test('a complete copy leaves the whole file', () async {
    final file = target();

    final ok = await writeStreamedFile(
      file: file,
      size: 5000,
      read: source(5000),
      chunk: 1024,
    );

    expect(ok, isTrue);
    expect(file.existsSync(), isTrue);
    expect(file.lengthSync(), 5000);
  });

  test('automatic export preserves an arrival and uses a free name', () async {
    final file = target('notes.txt');
    final saved = await writeStreamedFile(
      file: file,
      size: 3,
      replaceExisting: false,
      onDestinationOccupied: () => File(uncontestedPath(dir.path, 'notes.txt')),
      read: (_, _) async {
        file.writeAsStringSync('other export');
        return 'new'.codeUnits;
      },
    );
    expect(saved, isTrue);
    expect(file.readAsStringSync(), 'other export');
    expect(target('notes (1).txt').readAsStringSync(), 'new');
    expect(dir.listSync(), hasLength(2));
  });

  test(
    'a corrupt piece aborts automatic export without publishing a file',
    () async {
      final file = target('notes.txt')..writeAsStringSync('previous export');
      final bytes = Uint8List(2501)..fillRange(0, 2501, 42);
      final manifest = ContentManifest.fromBytes(
        'notes.txt',
        bytes,
        pieceSize: 1024,
      );
      bytes[2048] ^= 0xff;

      await expectLater(
        writeStreamedFile(
          file: file,
          size: manifest.size,
          chunk: manifest.pieceSize,
          replaceExisting: false,
          onDestinationOccupied: () =>
              File(uncontestedPath(dir.path, 'notes.txt')),
          read: (offset, want) async => requireVerifiedExportPiece(
            manifest,
            offset,
            Uint8List.sublistView(bytes, offset, offset + want),
          ),
        ),
        throwsA(
          isA<DocumentExportException>().having(
            (e) => e.stage,
            'stage',
            'source-integrity',
          ),
        ),
      );
      expect(file.readAsStringSync(), 'previous export');
      expect(dir.listSync().map((entry) => entry.path), [file.path]);
    },
  );

  test(
    'automatic export skips a directory occupying its chosen name',
    () async {
      final file = target('notes.txt');
      final link = Link(target('notes (1).txt').path);
      final saved = await writeStreamedFile(
        file: file,
        size: 3,
        replaceExisting: false,
        onDestinationOccupied: () =>
            File(uncontestedPath(dir.path, 'notes.txt')),
        read: (_, _) async {
          Directory(file.path).createSync();
          if (!Platform.isWindows) link.createSync(target('missing').path);
          return 'new'.codeUnits;
        },
      );
      expect(saved, isTrue);
      expect(Directory(file.path).existsSync(), isTrue);
      if (!Platform.isWindows) {
        expect(link.targetSync(), target('missing').path);
      }
      final suffix = Platform.isWindows ? 1 : 2;
      expect(target('notes ($suffix).txt').readAsStringSync(), 'new');
      expect(dir.listSync(), hasLength(suffix + 1));
    },
  );

  test('concurrent exports to the same name both survive', () async {
    final file = target('notes.txt');
    final bothReading = Completer<void>();
    var pending = 0;
    Future<bool> export(String value) => writeStreamedFile(
      file: file,
      size: value.length,
      replaceExisting: false,
      onDestinationOccupied: () => File(uncontestedPath(dir.path, 'notes.txt')),
      read: (_, _) async {
        if (++pending == 2) bothReading.complete();
        await bothReading.future;
        return value.codeUnits;
      },
    );
    expect(await Future.wait([export('first'), export('second')]), [
      true,
      true,
    ]);
    expect([
      file.readAsStringSync(),
      target('notes (1).txt').readAsStringSync(),
    ], unorderedEquals(['first', 'second']));
    expect(dir.listSync(), hasLength(2));
  });

  test('an oversized range leaves the prior file intact', () async {
    final file = target()..writeAsStringSync('prior');
    final saved = await writeStreamedFile(
      file: file,
      size: 4,
      read: (_, want) async => Uint8List(want + 1),
    );
    expect(saved, isFalse);
    expect(file.readAsStringSync(), 'prior');
    expect(dir.listSync(), hasLength(1));
  });

  test('a staged file with extra bytes is not published', () async {
    final file = target()..writeAsStringSync('prior');
    final saved = await writeStreamedFile(
      file: file,
      size: 4,
      read: source(4),
      wrapWrites: (writes) => (
        write: (bytes) async {
          await writes.write(Uint8List.fromList('extra'.codeUnits));
          await writes.write(bytes);
        },
        flush: writes.flush,
        close: writes.close,
      ),
    );
    expect(saved, isFalse);
    expect(file.readAsStringSync(), 'prior');
    expect(dir.listSync(), hasLength(1));
  });

  test('the next range waits for the current write', () async {
    final firstWrite = Completer<void>();
    final release = Completer<void>();
    final offsets = <int>[];
    final file = target();
    final saving = writeStreamedFile(
      file: file,
      size: 6,
      chunk: 3,
      read: (offset, want) async {
        offsets.add(offset);
        return Uint8List(want);
      },
      wrapWrites: (writes) => (
        write: (bytes) async {
          if (!firstWrite.isCompleted) firstWrite.complete();
          await release.future;
          await writes.write(bytes);
        },
        flush: writes.flush,
        close: writes.close,
      ),
    );
    try {
      await firstWrite.future;
      await Future<void>.delayed(Duration.zero);
      expect(offsets, [0]);
      expect(file.existsSync(), isFalse);
    } finally {
      release.complete();
      expect(await saving, isTrue);
    }
    expect(offsets, [0, 3]);
    expect(file.lengthSync(), 6);
  });

  test(
    'cancelled export discards staging while a source read remains parked',
    () async {
      final cancellation = ExportReadCancellation();
      final entered = Completer<void>();
      final held = Completer<List<int>?>();
      final file = target()..writeAsStringSync('prior');
      final saving = writeStreamedFile(
        file: file,
        size: 6,
        chunk: 3,
        cancellation: cancellation,
        read: (offset, want) {
          if (offset == 0) return Future.value(Uint8List(want));
          entered.complete();
          return held.future;
        },
      );
      await entered.future;
      expect(dir.listSync(), hasLength(2));
      cancellation.cancel();
      expect(await saving, isFalse);
      expect(file.readAsStringSync(), 'prior');
      expect(dir.listSync(), hasLength(1));
      held.completeError(StateError('late read'));
      await Future<void>.delayed(Duration.zero);
      expect(dir.listSync(), hasLength(1));
    },
  );

  test('cancellation joins the accepted write without publishing it', () async {
    final cancellation = ExportReadCancellation();
    final entered = Completer<void>();
    final held = Completer<void>();
    final file = target()..writeAsStringSync('prior');
    var settled = false, reads = 0;
    final saving = writeStreamedFile(
      file: file,
      size: 6,
      chunk: 3,
      cancellation: cancellation,
      read: (_, want) async {
        reads++;
        return Uint8List(want);
      },
      wrapWrites: (writes) => (
        write: (bytes) async {
          entered.complete();
          await held.future;
          await writes.write(bytes);
        },
        flush: writes.flush,
        close: writes.close,
      ),
    ).whenComplete(() => settled = true);
    await entered.future;
    cancellation.cancel();
    await Future<void>.delayed(Duration.zero);
    expect(settled, isFalse);
    held.complete();
    expect(await saving, isFalse);
    expect(reads, 1);
    expect(file.readAsStringSync(), 'prior');
    expect(dir.listSync(), hasLength(1));
  });

  test('an export retired during the last read never publishes', () async {
    var active = true;
    final file = target()..writeAsStringSync('prior');
    final saved = await writeStreamedFile(
      file: file,
      size: 4,
      stillOurs: () => active,
      read: (_, want) async {
        active = false;
        return Uint8List(want);
      },
    );
    expect(saved, isFalse);
    expect(file.readAsStringSync(), 'prior');
    expect(dir.listSync(), hasLength(1));
  });

  test(
    'a substitution during staging creation preserves both existing files',
    () async {
      final file = target()..writeAsStringSync('prior');
      final independent = target('independent')..writeAsStringSync('keep');
      final moved = target('moved');
      expect(posixChmod(independent.path, 0x1a4), 0);
      File? replaced;
      bool isStaging(String path) =>
          path.startsWith('${dir.path}/.xveil-part-');
      void substitute(File staging) => Zone.root.run(() {
        staging.renameSync(moved.path);
        replaced = independent.renameSync(staging.path);
      });

      final saved = await IOOverrides.runZoned<Future<bool>>(
        () => writeStreamedFile(file: file, size: 4, read: source(4)),
        createFile: (path) {
          final local = Zone.root.run(() => File(path));
          return isStaging(path)
              ? _FileOnCreate(local, () => substitute(local))
              : local;
        },
        fseGetTypeSync: (path, followLinks) => Zone.root.run(() {
          if (replaced == null && isStaging(path) && File(path).existsSync()) {
            substitute(File(path));
          }
          return FileSystemEntity.typeSync(path, followLinks: followLinks);
        }),
      );
      expect(replaced, isNotNull);
      expect(replaced!.existsSync(), isTrue);
      expect(saved, isFalse);
      expect(file.readAsStringSync(), 'prior');
      expect(replaced!.readAsStringSync(), 'keep');
      expect(posixLstat(replaced!.path)?.permissions, 0x1a4);
      expect(moved.lengthSync(), 0);
    },
    skip: !Platform.isMacOS && !Platform.isLinux,
  );

  test('a replacement staging file is neither published nor deleted', () async {
    final file = target()..writeAsStringSync('prior');
    final moved = target('moved');
    late File staging;
    final saved = await writeStreamedFile(
      file: file,
      size: 4,
      read: (_, want) async {
        staging = dir.listSync().whereType<File>().singleWhere(
          (entry) => entry.path != file.path,
        );
        staging.renameSync(moved.path);
        staging.writeAsStringSync('independent');
        return Uint8List(want);
      },
    );
    expect(saved, isFalse);
    expect(file.readAsStringSync(), 'prior');
    expect(staging.readAsStringSync(), 'independent');
    expect(moved.lengthSync(), 0);
  });

  test('a copy that stops short leaves NO file', () async {
    // A plausible-looking partial is worse than none: somebody opens it, sees
    // the first half of their document, and has no way to know the rest was
    // never written — and it is plaintext, outside the volume.
    final file = target();

    final ok = await writeStreamedFile(
      file: file,
      size: 5000,
      read: source(5000, stopAt: 2048),
      chunk: 1024,
    );

    expect(ok, isFalse);
    expect(
      file.existsSync(),
      isFalse,
      reason: 'a half-written document was left outside the volume',
    );
  });

  test('a read that THROWS leaves no file either', () async {
    // The ending that was missing: the old code deleted only on a short read,
    // so anything thrown mid-copy reached an outer catch with the partial
    // still on disk.
    final file = target();

    await expectLater(
      writeStreamedFile(
        file: file,
        size: 5000,
        read: (offset, want) async {
          if (offset > 0) throw const FileSystemException('storage went away');
          return Uint8List(1024);
        },
        chunk: 1024,
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(file.existsSync(), isFalse);
  });

  test(
    'cleanup refusal keeps the source error and reports the staged bytes',
    () async {
      if (posixEuid() == 0) return;
      final file = target()..writeAsStringSync('prior');
      final expected = Uint8List.fromList([7, 8]);
      try {
        await expectLater(
          writeStreamedFile(
            file: file,
            size: 4,
            chunk: 2,
            read: (offset, _) async {
              if (offset == 0) return expected;
              expect(posixChmod(dir.path, 0x140), 0);
              throw const DocumentExportException('source-integrity');
            },
          ),
          throwsA(
            isA<DocumentExportException>()
                .having(
                  (error) => error.stage,
                  'source error',
                  'source-integrity',
                )
                .having(
                  (error) => error.partialMayRemain,
                  'partial output',
                  true,
                )
                .having(
                  (error) => error.filesystemFailure?.accessDenied,
                  'cleanup access',
                  true,
                )
                .having(
                  (error) => error.permissionDenied,
                  'write denied',
                  false,
                ),
          ),
        );
        expect(file.readAsStringSync(), 'prior');
        final partial = dir.listSync().whereType<File>().singleWhere(
          (entry) => entry.path != file.path,
        );
        expect(partial.readAsBytesSync(), expected);
      } finally {
        posixChmod(dir.path, 0x1c0);
      }
    },
    skip: !Platform.isMacOS && !Platform.isLinux,
  );

  test('a moved partial export is preserved and reported', () async {
    final file = target()..writeAsStringSync('prior');
    final moved = target('moved');
    await expectLater(
      writeStreamedFile(
        file: file,
        size: 4,
        chunk: 2,
        read: (offset, _) async {
          if (offset == 0) return [7, 8];
          final staging = dir.listSync().whereType<File>().singleWhere(
            (entry) => entry.path != file.path,
          );
          staging.renameSync(moved.path);
          staging.writeAsStringSync('other file');
          return [9, 10];
        },
      ),
      throwsA(
        isA<DocumentExportException>()
            .having((error) => error.stage, 'stage', 'destination-changed')
            .having((error) => error.partialMayRemain, 'partial output', true),
      ),
    );
    expect(file.readAsStringSync(), 'prior');
    expect(moved.readAsBytesSync(), [7, 8]);
    final replacement = dir.listSync().whereType<File>().singleWhere(
      (entry) => entry.path != file.path && entry.path != moved.path,
    );
    expect(replacement.readAsStringSync(), 'other file');
  });

  test('editing a staged export in place protects the new bytes', () async {
    final oldTarget = target()..writeAsStringSync('prior');
    final edited = <int>[8, 9];
    late File staging;
    await expectLater(
      writeStreamedFile(
        file: oldTarget,
        size: 4,
        chunk: 2,
        read: (offset, _) async {
          if (offset == 0) return [1, 2];
          staging = dir.listSync().whereType<File>().singleWhere(
            (entry) => entry.path != oldTarget.path,
          );
          staging.writeAsBytesSync(edited);
          staging.setLastModifiedSync(DateTime.utc(2020));
          return [3, 4];
        },
      ),
      throwsA(
        isA<DocumentExportException>()
            .having((error) => error.stage, 'stage', 'destination-changed')
            .having((error) => error.partialMayRemain, 'partial output', true),
      ),
    );
    expect(oldTarget.readAsStringSync(), 'prior');
    expect(staging.readAsBytesSync(), edited);
  });

  test('editing after closing the staging handle blocks publication', () async {
    final oldTarget = target()..writeAsStringSync('prior');
    final edited = <int>[8, 9];
    late File staging;
    await expectLater(
      writeStreamedFile(
        file: oldTarget,
        size: 2,
        read: source(2),
        wrapWrites: (writes) => (
          write: writes.write,
          flush: writes.flush,
          close: () async {
            await writes.close();
            staging = dir.listSync().whereType<File>().singleWhere(
              (entry) => entry.path != oldTarget.path,
            );
            staging.writeAsBytesSync(edited);
            staging.setLastModifiedSync(DateTime.utc(2020));
          },
        ),
      ),
      throwsA(
        isA<DocumentExportException>()
            .having((error) => error.stage, 'stage', 'destination-changed')
            .having((error) => error.partialMayRemain, 'partial output', true),
      ),
    );
    expect(oldTarget.readAsStringSync(), 'prior');
    expect(staging.readAsBytesSync(), edited);
  });

  test('a close that fails is a failure, and still cleans up', () async {
    // Fail after closing the real handle to simulate a late filesystem error.
    final file = target();

    final ok = await writeStreamedFile(
      file: file,
      size: 2048,
      read: source(2048),
      chunk: 1024,
      wrapWrites: (writes) => (
        write: writes.write,
        flush: writes.flush,
        close: () async {
          await writes.close();
          throw const FileSystemException('close failed');
        },
      ),
    );

    // Reported, not thrown: every caller already handles false, and a copy
    // that flushed into nothing is a copy that did not happen.
    expect(ok, isFalse);
    expect(
      file.existsSync(),
      isFalse,
      reason: 'a failed flush left the partial behind',
    );
    expect(dir.listSync(), isEmpty);
  });

  test('an empty item still produces a file', () async {
    // Zero bytes is complete, not a failure. Deleting here would make an empty
    // document impossible to export.
    final file = target();

    expect(
      await writeStreamedFile(file: file, size: 0, read: source(0)),
      isTrue,
    );
    expect(file.existsSync(), isTrue);
    expect(file.lengthSync(), 0);
  });

  test('it leaves the target and nothing beside it', () async {
    // Whichever way it wrote, what remains is the document under its name. A
    // leftover `.xveil-part` is litter the person did not ask for, in a
    // directory they chose.
    final file = target();
    await writeStreamedFile(file: file, size: 64, read: source(64));

    final left = dir.listSync().map((entry) => p.basename(entry.path)).toList();
    expect(left, ['out.bin']);
  });

  group('an existing document the person chose', () {
    // `openWrite` truncates on open. Writing straight to the chosen path — the
    // sandbox fallback — therefore destroys the document at the moment the
    // copy begins, so a transfer that fails halfway leaves nothing
    // (report16 XV-03). A sibling is written instead wherever one can be
    // opened, and the target is replaced in one step at the end.
    test('survives a copy that fails', () async {
      final file = target('notes.txt')..writeAsStringSync('the original');

      final ok = await writeStreamedFile(
        file: file,
        size: 5000,
        read: source(5000, stopAt: 1024),
        chunk: 1024,
      );

      expect(ok, isFalse);
      expect(
        file.readAsStringSync(),
        'the original',
        reason: 'the document was destroyed by a copy that never finished',
      );
    });

    test('and is replaced whole by one that succeeds', () async {
      final file = target('notes.txt')..writeAsStringSync('the original');

      expect(
        await writeStreamedFile(file: file, size: 4096, read: source(4096)),
        isTrue,
      );
      expect(file.lengthSync(), 4096);
      expect(dir.listSync(), hasLength(1), reason: 'a temp was left behind');
    });

    test('an asynchronous write refusal leaves the original intact', () async {
      final file = target('notes.txt')..writeAsStringSync('the original');

      await expectLater(
        writeStreamedFile(
          file: file,
          size: 128,
          read: source(128),
          wrapWrites: (writes) => (
            write: (_) async =>
                throw const FileSystemException('Operation not permitted'),
            flush: writes.flush,
            close: writes.close,
          ),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(file.readAsStringSync(), 'the original');
      expect(dir.listSync(), hasLength(1));
    });

    test('the sibling is not at a name anybody could have guessed', () async {
      // Two things at once. A predictable `<target>.xveil-part` can be a
      // symlink somebody placed in advance — `openWrite` follows it and
      // truncates whatever it points at, before a byte of the export is
      // written. And two exports of one target shared that path, so the first
      // rename moved the file out from under the second.
      final file = target('notes.txt');
      final names = <String>[];

      Future<bool> export() => writeStreamedFile(
        file: file,
        size: 256,
        read: (offset, want) {
          names.add(
            dir.listSync().singleWhere((entry) => entry.path != file.path).path,
          );
          return source(256)(offset, want);
        },
      );

      expect(await export(), isTrue);
      expect(await export(), isTrue);

      expect(names, hasLength(2), reason: 'no sibling was used at all');
      expect(
        names.any((n) => n.endsWith('.xveil-part')),
        isFalse,
        reason: 'the sibling is at the predictable name again',
      );
      expect(
        names[0],
        isNot(names[1]),
        reason:
            'two exports of one target share a temporary path, so the '
            'first rename moves the file out from under the second',
      );
      expect(
        dir.listSync().map((entry) => p.basename(entry.path)).toList(),
        ['notes.txt'],
        reason: 'a temporary was left behind',
      );
    });

    test('a synchronous sibling refusal leaves the original intact', () async {
      final file = target('notes.txt')..writeAsStringSync('the original');
      await expectLater(
        writeStreamedFile(
          file: file,
          size: 128,
          read: source(128),
          wrapWrites: (_) =>
              throw const FileSystemException('Operation not permitted'),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(file.readAsStringSync(), 'the original');
      expect(dir.listSync(), hasLength(1));
    });
  });

  group('choosing where it goes', () {
    test('a name already taken does not get overwritten', () {
      target('notes.txt').writeAsStringSync('the original');

      final path = uncontestedPath(dir.path, 'notes.txt');

      expect(path, '${dir.path}/notes (1).txt');
      expect(target('notes.txt').readAsStringSync(), 'the original');
    });

    test('a free name is used as it stands', () {
      expect(uncontestedPath(dir.path, 'notes.txt'), '${dir.path}/notes.txt');
    });

    test('the extension stays where a person can read it', () {
      target('a.tar.gz').writeAsStringSync('x');

      expect(uncontestedPath(dir.path, 'a.tar.gz'), '${dir.path}/a.tar (1).gz');
    });
  });
  group('when every reasonable name is taken', () {
    // Returning the plain name after 999 collisions handed the caller a path
    // this had just established is TAKEN — which is the one thing the helper
    // exists to prevent (report16 XV-04).
    test('the answer is never a path known to be somebody else\'s', () {
      var asked = 0;
      final path = uncontestedPath(
        '/d',
        'notes.txt',
        exists: (p) {
          asked++;
          // Everything the numbering can produce is taken.
          return !p.contains(RegExp(r'\([0-9a-f]{8}\)'));
        },
      );
      expect(asked, greaterThan(999), reason: 'it gave up before trying');
      expect(path, isNot('/d/notes.txt'));
      expect(path, matches(RegExp(r'^/d/notes \([0-9a-f]{8}\)\.txt$')));
    });
    test('and two calls do not agree on it', () {
      // A fixed fallback would be the same collision one step along.
      String pick() => uncontestedPath(
        '/d',
        'notes.txt',
        exists: (p) => !p.contains(RegExp(r'\([0-9a-f]{8}\)')),
      );
      expect(pick(), isNot(pick()));
    });
  });
  group('a name that is already at the limit', () {
    // The suffix is the disambiguating part, so it is the last thing to lose.
    // Trimming to the byte bound and THEN adding ` (1)` comes back over it,
    // and a filesystem that truncates turns two different files into one.
    test('keeps its suffix and extension, and still fits', () {
      final long = 'ф' * 200; // 400 bytes in UTF-8.
      final path = uncontestedPath(
        '/d',
        '$long.txt',
        exists: (p) => p == '/d/$long.txt',
      );
      final leaf = path.substring('/d/'.length);
      expect(utf8.encode(leaf).length, lessThanOrEqualTo(maxFileNameBytes));
      expect(leaf, endsWith(' (1).txt'));
    });
    test('and never cuts a character in half', () {
      final long = '🙂' * 100; // 400 bytes, 4 per rune.
      final path = uncontestedPath(
        '/d',
        '$long.bin',
        exists: (p) => p == '/d/$long.bin',
      );
      final leaf = path.substring('/d/'.length);
      expect(utf8.encode(leaf).length, lessThanOrEqualTo(maxFileNameBytes));
      // Decodes cleanly: a half-cut rune would not.
      expect(utf8.decode(utf8.encode(leaf)), leaf);
    });
  });
}

final class _FileOnCreate implements File {
  _FileOnCreate(this._file, this._onCreate);

  final File _file;
  final void Function() _onCreate;

  @override
  String get path => _file.path;

  @override
  void createSync({bool recursive = false, bool exclusive = false}) {
    _file.createSync(recursive: recursive, exclusive: exclusive);
    _onCreate();
  }

  @override
  IOSink openWrite({
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
  }) => _file.openWrite(mode: mode, encoding: encoding);

  @override
  int lengthSync() => _file.lengthSync();

  @override
  File renameSync(String newPath) => _file.renameSync(newPath);

  @override
  void deleteSync({bool recursive = false}) =>
      _file.deleteSync(recursive: recursive);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
