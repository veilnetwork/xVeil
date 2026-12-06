import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/domain/data_transfer.dart';
import 'package:xveil/domain/sovereign_secret.dart';

/// A KDF cost nobody would ship, so the tests do not pay for the real one.
/// The archive carries its own parameters, which is exactly what lets this
/// work — and what the test at the end checks.
TransferSeal cheap() => TransferSeal(
  salt: Uint8List.fromList(List<int>.generate(16, (i) => i)),
  memoryKib: 1024,
  iterations: 1,
  parallelism: 1,
  chunkBytes: 64 * 1024,
);

/// A node id shaped like a real one: the header refuses anything else, and a
/// test that used a short stand-in would be testing a file the app cannot
/// write.
const kTestNodeId =
    'aabbccdd00112233445566778899aabbccdd00112233445566778899aabbccdd';

TransferHeader headerFor({
  bool keys = false,
  bool files = false,
  Map<String, int> counts = const {},
  int fileBytes = 0,
}) => TransferHeader(
  createdMs: 1757000000000,
  nodeIdHex: kTestNodeId,
  includesIdentity: keys,
  includesFiles: files,
  counts: counts,
  fileBytes: fileBytes,
);

Future<Uint8List> write(
  List<TransferRecord> records, {
  String? password,
  TransferHeader? header,
}) async {
  final out = BytesBuilder();
  final w = await DataTransferWriter.open(
    sink: (b) async => out.add(b),
    header: header ?? headerFor(),
    password: password,
    cost: password == null ? null : cheap(),
  );
  for (final r in records) {
    await w.add(r);
  }
  await w.close();
  return out.takeBytes();
}

Future<List<TransferRecord>> read(Uint8List bytes, {String? password}) async {
  final r = await DataTransferReader.open(Stream.value(bytes));
  return r.records(password: password).toList();
}

Uint8List body(String s) => Uint8List.fromList(utf8.encode(s));

void main() {
  test('sealed records drain all complete chunks before add returns', () async {
    var emitted = 0;
    final writer = await DataTransferWriter.open(
      header: headerFor(files: true),
      password: 'test password',
      cost: cheap(),
      sink: (bytes) async => emitted += bytes.length,
    );
    const length = 3 * 1024 * 1024;
    for (var i = 0; i < 4; i++) {
      final before = emitted;
      await writer.add(
        TransferRecord(
          kind: TransferRecordKind.file,
          meta: {'id': 'file-$i'},
          payload: Uint8List(length),
        ),
      );
      expect(
        emitted - before,
        greaterThanOrEqualTo(length),
        reason: 'a completed record must not leave full chunks staged',
      );
    }
    await writer.close();
  });


  group('streamed file reader', () {
    for (final password in [null, 'fixture password']) {
      test('reads sequential pieces and then the next record (sealed=${password != null})',
          () async {
        final archive = await write([
          TransferRecord(kind: TransferRecordKind.file, payload: body('123456')),
          const TransferRecord(kind: TransferRecordKind.setting,
            meta: {'key': 'fixture', 'v': 'next'}),
        ], password: password);
        final reader = await DataTransferReader.open(Stream.value(archive));
        TransferFilePayload? file;
        var count = 0;
        await for (final record in reader.records(
          password: password,
          streamFilePayloadsAbove: 2,
        )) {
          if (count++ == 0) {
            expect(record.payload, isNull);
            expect(record.payloadLength, 6);
            file = record.streamedPayload!;
            expect(await file.readExact(2), body('12'));
            expect(await file.readExact(4), body('3456'));
            expect(file.remaining, 0);
          } else {
            expect(record.meta['v'], 'next');
          }
        }
        expect(count, 2);
        await expectLater(file!.readExact(1), throwsStateError);
      });
    }

    test('a large lazy source supplies only the requested piece before cancel',
        () async {
      const length = 64 * 1024 * 1024;
      const chunkSize = 64 * 1024;
      var produced = 0;
      var closed = false;
      Stream<List<int>> archive() async* {
        try {
          yield body('$kDataTransferMagic\n${jsonEncode(headerFor(files: true).toJson())}\n');
          yield body('{"k":"file","n":$length}\n');
          for (var offset = 0; offset < length; offset += chunkSize) {
            produced += chunkSize;
            yield Uint8List(chunkSize);
          }
          yield body('{"k":"end"}\n');
        } finally {
          closed = true;
        }
      }
      final reader = await DataTransferReader.open(archive());
      await for (final record in reader.records(streamFilePayloadsAbove: 1024)) {
        expect(record.payload, isNull);
        expect(record.payloadLength, length);
        expect((await record.streamedPayload!.readExact(chunkSize * 4)).length,
          chunkSize * 4);
        expect(produced, lessThanOrEqualTo(chunkSize * 5));
        break;
      }
      expect(closed, true);
      expect(produced, lessThan(length));
    });

    test('cannot silently advance past an unconsumed file', () async {
      final archive = await write([
        TransferRecord(kind: TransferRecordKind.file, payload: body('123456')),
        const TransferRecord(kind: TransferRecordKind.profile),
      ]);
      final reader = await DataTransferReader.open(Stream.value(archive));
      await expectLater(
        reader.records(streamFilePayloadsAbove: 1).toList(),
        throwsStateError,
      );
    });

    test('cancellation invalidates the file view without requiring a drain',
        () async {
      final archive = await write([
        TransferRecord(kind: TransferRecordKind.file, payload: body('123456')),
      ]);
      final reader = await DataTransferReader.open(Stream.value(archive));
      late TransferFilePayload file;
      await for (final record in reader.records(streamFilePayloadsAbove: 1)) {
        file = record.streamedPayload!;
        expect(await file.readExact(2), body('12'));
        break;
      }
      await expectLater(file.readExact(1), throwsStateError);
    });

    test('identity configuration has an independent bounded record size',
        () async {
      final tooLarge = kTransferMaxIdentityConfigBytes + 1;
      final bytes = BytesBuilder()
        ..add(body('$kDataTransferMagic\n${jsonEncode(headerFor().toJson())}\n'))
        ..add(body('{"k":"identity","n":$tooLarge}\n'));
      final reader = await DataTransferReader.open(Stream.value(bytes.takeBytes()));
      final failure = throwsA(isA<TransferException>().having(
        (e) => e.failure, 'failure', TransferFailure.recordTooLarge,
      ));
      await expectLater(
        reader.records(onlyKinds: {TransferRecordKind.profile}).toList(),
        failure,
      );
      await expectLater(write([
        TransferRecord(kind: TransferRecordKind.identity,
          payload: Uint8List(tooLarge)),
      ]), failure);
    });
  });

  group('open archive', () {
    final corruptRecord = throwsA(
      isA<TransferException>().having(
        (error) => error.failure,
        'failure',
        TransferFailure.corrupt,
      ),
    );

    for (final (label, record) in <(String, List<int>)>[
      ('non-string kind', body('{"k":7}\n')),
      ('missing kind', body('{"name":"profile"}\n')),
      ('negative length', body('{"k":"profile","n":-1}\n')),
      ('non-integer length', body('{"k":"profile","n":"1"}\n')),
      ('invalid UTF-8', [0xff, 0x0a]),
    ]) {
      test('$label is a corrupt record', () async {
        final bytes = BytesBuilder()
          ..add(body('$kDataTransferMagic\n'))
          ..add(body('${jsonEncode(headerFor().toJson())}\n'))
          ..add(record)
          ..add(body('{"k":"end"}\n'));
        await expectLater(read(bytes.takeBytes()), corruptRecord);
      });
    }

    test('an unknown textual kind still skips its framed payload', () async {
      final bytes = BytesBuilder()
        ..add(body('$kDataTransferMagic\n'))
        ..add(body('${jsonEncode(headerFor().toJson())}\n'))
        ..add(body('{"k":"future","n":4}\nD\nAT'))
        ..add(body('{"k":"profile","displayName":"Me"}\n{"k":"end"}\n'));
      final records = await read(bytes.takeBytes());
      expect(records.single.meta['displayName'], 'Me');
    });

    test('a truncated excluded payload still fails the read', () async {
      final bytes = BytesBuilder()
        ..add(
          body('$kDataTransferMagic\n${jsonEncode(headerFor().toJson())}\n'),
        )
        ..add(body('{"k":"profile","displayName":"Me"}\n'))
        ..add(body('{"k":"file","n":8}\n123'));
      final reader = await DataTransferReader.open(
        Stream.value(bytes.takeBytes()),
      );
      await expectLater(
        reader.records(onlyKinds: const {TransferRecordKind.profile}).toList(),
        throwsA(
          isA<TransferException>().having(
            (e) => e.failure,
            'failure',
            TransferFailure.truncated,
          ),
        ),
      );
    });

    test(
      'a credential over its limit is refused before pulling payload',
      () async {
        final length = kMaxSovereignCredentialBytes + 1;
        var payloadRequested = false;
        Stream<List<int>> source() async* {
          yield body(
            '$kDataTransferMagic\n${jsonEncode(headerFor(keys: true).toJson())}\n',
          );
          yield body('{"k":"credential","n":$length}\n');
          payloadRequested = true;
          yield Uint8List(length);
        }

        final reader = await DataTransferReader.open(source());
        await expectLater(
          reader
              .records(onlyKinds: const {TransferRecordKind.credential})
              .toList(),
          throwsA(
            isA<TransferException>().having(
              (e) => e.failure,
              'failure',
              TransferFailure.recordTooLarge,
            ),
          ),
        );
        expect(payloadRequested, isFalse);

        await expectLater(
          write([
            TransferRecord(
              kind: TransferRecordKind.credential,
              payload: Uint8List(length),
            ),
          ]),
          throwsA(
            isA<TransferException>().having(
              (e) => e.failure,
              'failure',
              TransferFailure.recordTooLarge,
            ),
          ),
        );
      },
    );

    test(
      'record metadata cannot override the kind or payload length',
      () async {
        final records = await read(
          await write([
            const TransferRecord(
              kind: TransferRecordKind.profile,
              meta: {'k': 'end', 'n': 12, 'displayName': 'Me'},
            ),
          ]),
        );
        expect(records.single.kind, TransferRecordKind.profile);
        expect(records.single.payload, isNull);
      },
    );

    test('a malformed seal salt is reported as a corrupt header', () async {
      final head = headerFor().toJson()
        ..['seal'] = (cheap().toJson()..['salt'] = '!');
      await expectLater(
        DataTransferReader.open(
          Stream.value(body('$kDataTransferMagic\n${jsonEncode(head)}\n')),
        ),
        corruptRecord,
      );
    });

    for (final (label, fields) in <(String, Map<String, Object?>)>[
      ('an out-of-range future date', {'created': 8640000000000001}),
      ('an out-of-range past date', {'created': -8640000000000001}),
      ('a null version number', {'v': null}),
      ('a version number encoded as a decimal', {'v': 1.0}),
      ('a null seal', {'seal': null}),
      ('an impossible Argon2id memory layout', {
        'seal': cheap().toJson()..['m'] = 7,
      }),
    ]) {
      test('$label is refused as a damaged header', () async {
        final head = {...headerFor().toJson(), ...fields};
        await expectLater(
          DataTransferReader.open(
            Stream.value(body('$kDataTransferMagic\n${jsonEncode(head)}\n')),
          ),
          corruptRecord,
        );
      });
    }

    test('a future header version remains an unsupported archive', () async {
      final head = headerFor().toJson()..['v'] = 2;
      await expectLater(
        DataTransferReader.open(
          Stream.value(body('$kDataTransferMagic\n${jsonEncode(head)}\n')),
        ),
        throwsA(
          isA<TransferException>().having(
            (error) => error.failure,
            'failure',
            TransferFailure.unsupportedVersion,
          ),
        ),
      );
    });

    test('a complete metadata line still has a size limit', () async {
      final bytes = BytesBuilder()
        ..add(body('$kDataTransferMagic\n'))
        ..add(body('${jsonEncode(headerFor().toJson())}\n'))
        ..add(
          body(
            '{"k":"profile","displayName":"${'a' * kTransferMaxLineBytes}"}\n',
          ),
        )
        ..add(body('{"k":"end"}\n'));
      await expectLater(
        read(bytes.takeBytes()),
        throwsA(
          isA<TransferException>().having(
            (error) => error.failure,
            'failure',
            TransferFailure.recordTooLarge,
          ),
        ),
      );
    });

    test(
      'the writer refuses oversized metadata before emitting a record',
      () async {
        final output = BytesBuilder();
        final writer = await DataTransferWriter.open(
          sink: (bytes) async => output.add(bytes),
          header: headerFor(),
        );
        final before = output.length;
        await expectLater(
          writer.add(
            TransferRecord(
              kind: TransferRecordKind.profile,
              meta: {'displayName': 'a' * kTransferMaxLineBytes},
            ),
          ),
          throwsA(isA<TransferException>()),
        );
        expect(output.length, before);
        await writer.close();
        expect(await read(output.takeBytes()), isEmpty);
      },
    );

    test('records come back exactly as they went in', () async {
      final archive = await write([
        const TransferRecord(
          kind: TransferRecordKind.sync,
          meta: {'b': '{"v":1,"k":"contactUp","id":"peer","ts":7,"p":{}}'},
        ),
        TransferRecord(
          kind: TransferRecordKind.file,
          meta: const {'id': 'f1', 'name': 'note.txt'},
          payload: body('hello file'),
        ),
      ]);

      final got = await read(archive);
      expect(got, hasLength(2));
      expect(got[0].kind, TransferRecordKind.sync);
      expect(got[0].meta['b'], contains('contactUp'));
      expect(got[1].kind, TransferRecordKind.file);
      expect(got[1].meta['id'], 'f1');
      expect(utf8.decode(got[1].payload!), 'hello file');
    });

    test('an EMPTY file is a file, and comes back as one', () async {
      // The export counts it and the writer wrote it; the reader turned a
      // zero-length payload into null and the importer skipped every record
      // with a null payload — so an empty file was exported and never
      // restored (report27 X04).
      final archive = await write([
        TransferRecord(
          kind: TransferRecordKind.file,
          meta: const {'id': 'empty', 'name': 'nothing.txt'},
          payload: Uint8List(0),
        ),
      ]);

      final got = await read(archive);
      expect(got, hasLength(1));
      expect(got.single.meta['id'], 'empty');
      expect(
        got.single.payload,
        isNotNull,
        reason: 'a file that exists and is empty is not a missing payload',
      );
      expect(got.single.payload, isEmpty);
    });

    test('a record with NO payload still reads as having none', () async {
      final archive = await write([
        const TransferRecord(
          kind: TransferRecordKind.profile,
          meta: {'displayName': 'Me'},
        ),
      ]);
      final got = await read(archive);
      expect(got.single.payload, isNull);
    });

    test('the header is readable without reading the body', () async {
      final archive = await write([
        const TransferRecord(kind: TransferRecordKind.profile, meta: {'n': 1}),
      ], header: headerFor(keys: true, counts: {'sync': 12}, fileBytes: 99));

      final r = await DataTransferReader.open(Stream.value(archive));
      expect(r.header.nodeIdHex, kTestNodeId);
      expect(r.header.includesIdentity, isTrue);
      expect(r.header.counts['sync'], 12);
      expect(r.header.fileBytes, 99);
      expect(r.header.isSealed, isFalse);
    });

    test('a file that is not one of ours is refused by its first line', () async {
      await expectLater(
        DataTransferReader.open(Stream.value(body('not an archive at all\n'))),
        throwsA(
          isA<TransferException>().having(
            (e) => e.failure,
            'failure',
            TransferFailure.notAnArchive,
          ),
        ),
      );
    });

    test('a later format generation says so, rather than "not ours"', () async {
      await expectLater(
        DataTransferReader.open(Stream.value(body('XVEILBK9\n{}\n'))),
        throwsA(
          isA<TransferException>().having(
            (e) => e.failure,
            'failure',
            TransferFailure.unsupportedVersion,
          ),
        ),
      );
    });
  });

  group('sealed archive', () {
    test('a selective read still authenticates excluded chunks', () async {
      const password = 'fixture password';
      final archive = await write([
        TransferRecord(
          kind: TransferRecordKind.file,
          payload: Uint8List(180000),
        ),
        const TransferRecord(
          kind: TransferRecordKind.profile,
          meta: {'displayName': 'Me'},
        ),
      ], password: password);
      Stream<List<int>> split() async* {
        const step = 5119;
        for (var offset = 0; offset < archive.length; offset += step) {
          yield Uint8List.sublistView(
            archive,
            offset,
            (offset + step).clamp(0, archive.length),
          );
        }
      }

      final reader = await DataTransferReader.open(split());
      final records = await reader
          .records(
            password: password,
            onlyKinds: const {TransferRecordKind.profile},
          )
          .toList();
      expect(records.single.meta['displayName'], 'Me');

      final firstFrame = archive.indexOf(0x0a, archive.indexOf(0x0a) + 1) + 1;
      final firstLength = ByteData.sublistView(
        archive,
      ).getUint32(firstFrame, Endian.little);
      archive[firstFrame + 4 + firstLength + 4] ^= 0x80;
      final damaged = await DataTransferReader.open(split());
      await expectLater(
        damaged
            .records(
              password: password,
              onlyKinds: const {TransferRecordKind.profile},
            )
            .toList(),
        throwsA(
          isA<TransferException>().having(
            (e) => e.failure,
            'failure',
            TransferFailure.corrupt,
          ),
        ),
      );
    });

    test('the right password gives the records back', () async {
      final archive = await write([
        TransferRecord(
          kind: TransferRecordKind.file,
          meta: const {'id': 'f1'},
          payload: body('secret bytes'),
        ),
      ], password: 'correct horse');

      final got = await read(archive, password: 'correct horse');
      expect(got, hasLength(1));
      expect(utf8.decode(got.single.payload!), 'secret bytes');
    });

    test('the body really is sealed — the plaintext is not in the file', () async {
      final archive = await write([
        TransferRecord(
          kind: TransferRecordKind.file,
          meta: const {'id': 'f1'},
          payload: body('the-quick-brown-fox'),
        ),
      ], password: 'pw');

      expect(
        utf8.decode(archive, allowMalformed: true),
        isNot(contains('the-quick-brown-fox')),
      );
      // The header, though, stays readable: that is the point of it.
      expect(utf8.decode(archive, allowMalformed: true), contains(kTestNodeId));
    });

    test('a wrong password is named as such, not as damage', () async {
      final archive = await write([
        const TransferRecord(kind: TransferRecordKind.profile),
      ], password: 'right');

      await expectLater(
        read(archive, password: 'wrong'),
        throwsA(
          isA<TransferException>().having(
            (e) => e.failure,
            'failure',
            TransferFailure.badPassword,
          ),
        ),
      );
    });

    test('a sealed archive read without a password says it needs one', () async {
      final archive = await write([
        const TransferRecord(kind: TransferRecordKind.profile),
      ], password: 'pw');

      await expectLater(
        read(archive),
        throwsA(
          isA<TransferException>().having(
            (e) => e.failure,
            'failure',
            TransferFailure.badPassword,
          ),
        ),
      );
    });

    test('editing the header breaks the body it describes', () async {
      final archive = await write([
        const TransferRecord(kind: TransferRecordKind.profile),
      ], header: headerFor(keys: false), password: 'pw');

      // Flip the claim "no keys inside" to "keys inside" — the lie a reader
      // would act on. Patched in the BYTES, same length, so nothing else about
      // the file changes: the header is authenticated as associated data, so
      // the body no longer opens.
      final needle = utf8.encode('"keys":false');
      final replacement = utf8.encode('"keys":true '); // same length
      var at = -1;
      for (var i = 0; i + needle.length <= archive.length; i++) {
        var hit = true;
        for (var j = 0; j < needle.length; j++) {
          if (archive[i + j] != needle[j]) {
            hit = false;
            break;
          }
        }
        if (hit) {
          at = i;
          break;
        }
      }
      expect(at, greaterThan(0), reason: 'the header should say keys:false');
      final edited = Uint8List.fromList(archive);
      edited.setRange(at, at + replacement.length, replacement);

      await expectLater(
        read(edited, password: 'pw'),
        throwsA(isA<TransferException>()),
      );
    });

    test('payloads larger than one chunk survive the round trip', () async {
      // Three chunks and a bit, at the cheap chunk size.
      final big = Uint8List(64 * 1024 * 3 + 777);
      for (var i = 0; i < big.length; i++) {
        big[i] = i & 0xff;
      }
      final archive = await write([
        TransferRecord(
          kind: TransferRecordKind.file,
          meta: const {'id': 'big'},
          payload: big,
        ),
      ], password: 'pw');

      final got = await read(archive, password: 'pw');
      expect(got.single.payload, equals(big));
    });
  });

  group('truncation', () {
    test('a cut sealed archive is refused, not read as short', () async {
      final big = Uint8List(64 * 1024 * 2);
      final archive = await write([
        TransferRecord(
          kind: TransferRecordKind.file,
          meta: const {'id': 'big'},
          payload: big,
        ),
      ], password: 'pw');

      final cut = Uint8List.sublistView(archive, 0, archive.length ~/ 2);
      await expectLater(
        read(cut, password: 'pw'),
        throwsA(
          isA<TransferException>().having(
            (e) => e.failure,
            'failure',
            TransferFailure.truncated,
          ),
        ),
      );
    });

    test('a cut open archive is refused too — the end marker is what says so',
        () async {
      final archive = await write([
        TransferRecord(
          kind: TransferRecordKind.file,
          meta: const {'id': 'f'},
          payload: body('0123456789' * 100),
        ),
      ]);

      final cut = Uint8List.sublistView(archive, 0, archive.length - 40);
      await expectLater(
        read(cut),
        throwsA(
          isA<TransferException>().having(
            (e) => e.failure,
            'failure',
            TransferFailure.truncated,
          ),
        ),
      );
    });
  });

  test('an archive that stops on a record boundary is refused', () async {
    // The nasty shape: every record in the file is COMPLETE, the file simply
    // ends. Nothing is half-read, so no length check can notice — only the
    // absent end marker says the rest was lost. Cutting mid-payload is caught
    // by the payload length and proves nothing about this.
    final out = BytesBuilder()
      ..add(utf8.encode('$kDataTransferMagic\n'))
      ..add(utf8.encode('${jsonEncode(headerFor().toJson())}\n'))
      ..add(utf8.encode('{"k":"file","id":"one","n":3}\n'))
      ..add(utf8.encode('abc'))
      ..add(utf8.encode('{"k":"file","id":"two","n":3}\n'))
      ..add(utf8.encode('def'));

    await expectLater(
      read(out.takeBytes()),
      throwsA(
        isA<TransferException>().having(
          (e) => e.failure,
          'failure',
          TransferFailure.truncated,
        ),
      ),
    );
  });

  group('the reader owns what it opened (report24 XV24-W6/W7)', () {
    test('the source is released when the read ends', () async {
      var cancelled = false;
      final archive = await write([
        const TransferRecord(kind: TransferRecordKind.profile),
      ]);
      final controller = StreamController<List<int>>();
      controller.onCancel = () => cancelled = true;
      controller.add(archive);

      final reader = await DataTransferReader.open(controller.stream);
      await reader.records().toList();

      expect(
        cancelled,
        isTrue,
        reason: 'reaching the end is not the same as letting go of the file',
      );
    });

    test('a preview releases the source too', () async {
      var cancelled = false;
      final archive = await write([
        const TransferRecord(kind: TransferRecordKind.profile),
      ]);
      final controller = StreamController<List<int>>();
      controller.onCancel = () => cancelled = true;
      controller.add(archive);

      final reader = await DataTransferReader.open(controller.stream);
      expect(reader.header.nodeIdHex, kTestNodeId);
      await reader.close();

      expect(cancelled, isTrue);
    });

    /// A refusal releases it too — the reader may never exist.
    ///
    /// `open` subscribes before it has read a byte, and every refusal after
    /// that used to leave with the subscription held: a wrong magic, a newer
    /// generation, a truncated or unparseable header. The caller has no reader
    /// to close, so for a file that is an open handle nobody is coming back
    /// for (report27 X09).
    test('a refused archive releases the source as well', () async {
      Future<void> refuses(String label, List<int> body) async {
        var cancelled = false;
        final controller = StreamController<List<int>>();
        controller.onCancel = () => cancelled = true;
        controller.add(body);
        await expectLater(
          DataTransferReader.open(controller.stream),
          throwsA(isA<TransferException>()),
          reason: 'premise: $label has to be refused',
        );
        expect(
          cancelled,
          isTrue,
          reason:
              '$label was refused with the source still subscribed — the '
              'caller got no reader, so nothing can close it',
        );
      }

      await refuses('a file that is not an archive', utf8.encode('nonsense\n'));
      await refuses(
        'an archive from a later generation',
        utf8.encode('XVEILBK9\n'),
      );
      await refuses(
        'an archive whose header is not JSON',
        utf8.encode('$kDataTransferMagic\nnot json\n'),
      );
      await refuses(
        'an archive whose header is JSON but not a header',
        utf8.encode('$kDataTransferMagic\n{"not":"a header"}\n'),
      );
    });

    /// And a sealed archive opened without the password.
    test('a sealed archive with no password releases the source', () async {
      var cancelled = false;
      final archive = await write([
        const TransferRecord(kind: TransferRecordKind.profile),
      ], password: 'sealed-with-a-password');
      final controller = StreamController<List<int>>();
      controller.onCancel = () => cancelled = true;
      controller.add(archive);

      final reader = await DataTransferReader.open(controller.stream);
      await expectLater(
        reader.records().toList(),
        throwsA(isA<TransferException>()),
      );
      expect(
        cancelled,
        isTrue,
        reason: 'the records were refused with the source still subscribed',
      );
    });

    /// A frame length out of the file is bounded from above, not just below.
    ///
    /// It is a uint32 — up to four gibibytes — and only the floor was checked,
    /// so the reader accumulated whatever the file declared before the AEAD
    /// could say a word about it. The header already declares `chunkBytes`,
    /// validated when it was parsed, and the writer seals at most that much:
    /// the ceiling was available all along (report27 X03).
    test('a frame declaring more than the header allows is refused', () async {
      const password = 'open sesame';
      final archive = await write([
        const TransferRecord(kind: TransferRecordKind.profile),
      ], password: password);

      // Past the magic and the header line, the body is `[len32][sealed]`.
      final firstNl = archive.indexOf(0x0a);
      final secondNl = archive.indexOf(0x0a, firstNl + 1);
      final bodyAt = secondNl + 1;
      final tampered = Uint8List.fromList(archive);
      ByteData.sublistView(tampered, bodyAt, bodyAt + 4)
          .setUint32(0, 0xFFFFFFFF, Endian.little);

      final reader = await DataTransferReader.open(Stream.value(tampered));
      await expectLater(
        reader.records(password: password).toList(),
        throwsA(
          isA<TransferException>().having(
            (e) => e.failure,
            'failure',
            TransferFailure.corrupt,
          ),
        ),
        reason:
            'a four-gibibyte frame was accepted as a length to go and read',
      );
      await reader.close();
    });

    /// A file with no newline is not read until it runs out of memory.
    ///
    /// Every line in this format is small JSON — the magic, the header, one
    /// metadata object per record — and the reader had no bound at all: it
    /// pulled until it found a newline or the stream ended, holding everything
    /// it had seen. Pointing the importer at a large file that happens to
    /// contain no newline accumulates the whole of it before anything can
    /// judge it, and the file is chosen BEFORE the password is asked for
    /// (report27 X03).
    test('a file with no newline is refused rather than accumulated', () async {
      var delivered = 0;
      // Two mebibytes with no newline anywhere, arriving in 64 KiB pieces,
      // and nothing ever closes the stream — exactly what a large binary file
      // looks like to this reader.
      final source = () async* {
        for (var i = 0; i < 64; i++) {
          delivered += 1;
          yield Uint8List(32 * 1024)..fillRange(0, 32 * 1024, 0x41);
        }
        // Past the ceiling the reader must already have refused; if it gets
        // here it has held everything above.
        for (var i = 0; i < 4096; i++) {
          delivered += 1;
          yield Uint8List(32 * 1024)..fillRange(0, 32 * 1024, 0x41);
        }
      }();

      await expectLater(
        DataTransferReader.open(source),
        throwsA(isA<TransferException>()),
      );
      expect(
        delivered * 32 * 1024,
        lessThanOrEqualTo(kTransferMaxLineBytes + 64 * 1024),
        reason:
            'the reader took ${delivered * 32 * 1024} bytes before refusing — '
            'it is accumulating the file rather than judging it',
      );
    });

    test('a record declaring more than the ceiling is refused unread', () async {
      final out = BytesBuilder()
        ..add(utf8.encode('$kDataTransferMagic\n'))
        ..add(utf8.encode('${jsonEncode(headerFor().toJson())}\n'))
        // Half a gigabyte, declared by a file we did not write. Nothing is
        // allocated for it: the length is an untrusted number.
        ..add(utf8.encode('{"k":"file","id":"huge","n":536870912}\n'));

      await expectLater(
        read(out.takeBytes()),
        throwsA(
          isA<TransferException>().having(
            (e) => e.failure,
            'failure',
            TransferFailure.recordTooLarge,
          ),
        ),
      );
    });

    test('a header without a real node id is not an archive we trust', () async {
      final head = Map<String, dynamic>.of(headerFor().toJson())
        ..['node'] = 'short';
      final out = BytesBuilder()
        ..add(utf8.encode('$kDataTransferMagic\n'))
        ..add(utf8.encode('${jsonEncode(head)}\n'))
        ..add(utf8.encode('{"k":"end"}\n'));

      await expectLater(
        DataTransferReader.open(Stream.value(out.takeBytes())),
        throwsA(isA<TransferException>()),
      );
    });
  });

  test('a record from a newer vocabulary is skipped, and the rest still reads',
      () async {
    // Hand-built, because the writer cannot emit a kind it does not have.
    final out = BytesBuilder()
      ..add(utf8.encode('$kDataTransferMagic\n'))
      ..add(utf8.encode('${jsonEncode(headerFor().toJson())}\n'))
      ..add(utf8.encode('{"k":"fromTheFuture","n":5}\n'))
      ..add(utf8.encode('12345'))
      ..add(utf8.encode('{"k":"file","id":"after","n":3}\n'))
      ..add(utf8.encode('abc'))
      ..add(utf8.encode('{"k":"end"}\n'));

    final got = await read(out.takeBytes());
    expect(got, hasLength(1));
    expect(got.single.meta['id'], 'after');
    expect(utf8.decode(got.single.payload!), 'abc');
  });

  test('a header may not ask for an unbounded KDF (report24 CH-W2)', () async {
    // The seal's cost is acted on BEFORE any tag is checked: a file somebody
    // sent decides how much memory the reader allocates. Refused, not clamped
    // — a clamped cost derives a different key and would report a wrong
    // password for an archive that is merely too expensive.
    final archive = await write([
      const TransferRecord(kind: TransferRecordKind.profile),
    ], password: 'pw');

    final text = utf8.decode(archive, allowMalformed: true);
    final head = text.substring(text.indexOf('{'), text.indexOf('}\n') + 1);
    final greedy = head.replaceFirst('"m":1024', '"m":8388608'); // 8 GiB
    expect(greedy, isNot(head));

    final bytes = BytesBuilder()
      ..add(utf8.encode('$kDataTransferMagic\n'))
      ..add(utf8.encode('$greedy\n'))
      ..add(utf8.encode('{"k":"end"}\n'));

    await expectLater(
      DataTransferReader.open(Stream.value(bytes.takeBytes())),
      throwsA(isA<TransferException>()),
    );
  });

  test('an archive carries the cost it was written with, so it still opens',
      () async {
    final archive = await write([
      const TransferRecord(kind: TransferRecordKind.profile),
    ], password: 'pw');

    final r = await DataTransferReader.open(Stream.value(archive));
    expect(r.header.seal!.memoryKib, cheap().memoryKib);
    expect(r.header.seal!.iterations, cheap().iterations);
    // And reading it uses those, not today's constants.
    expect(await r.records(password: 'pw').toList(), hasLength(1));
  });
}
