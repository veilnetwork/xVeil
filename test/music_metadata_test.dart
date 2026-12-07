import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/domain/music_metadata.dart';
import 'package:xveil/domain/range_source.dart';

import 'support/music_tag_fixture.dart';

List<int> le32(int n) => [
  n & 255,
  (n >> 8) & 255,
  (n >> 16) & 255,
  (n >> 24) & 255,
];
List<int> be32(int n) => le32(n).reversed.toList();
RangeSource of(Uint8List bytes) => RangeSource(
  size: bytes.length,
  read: (offset, length) async =>
      Uint8List.sublistView(bytes, offset, offset + length),
);
List<int> comments(List<String> fields) => [
  ...le32(4),
  ...ascii.encode('test'),
  ...le32(fields.length),
  for (final value in fields) ...[
    ...le32(utf8.encode(value).length),
    ...utf8.encode(value),
  ],
];
List<int> box(String type, List<int> body) => [
  ...be32(body.length + 8),
  ...latin1.encode(type),
  ...body,
];

void main() {
  test('ID3 v2.4 Unicode and track metadata', () async {
    final info = await readMusicMetadata(of(taggedMp3()));
    expect(info.toJson(), {
      'title': 'Track name',
      'artist': 'Альфа',
      'album': 'Album One',
      'genre': 'Jazz',
      'track': '3/12',
    });
    expect(info.matches('альфа'), isTrue);
    expect(MusicMetadata.clean('safe\u202eName\u0000discard'), 'safe Name');
  });
  test('FLAC skips a large picture rather than reading it', () async {
    final tag = comments([
      'TITLE=Song',
      'ARTIST=Artist',
      'ALBUM=Album',
      'GENRE=Rock',
    ]);
    const pictureSize = 8 * 1024 * 1024;
    final prefix = Uint8List.fromList([
      ...ascii.encode('fLaC'),
      6,
      (pictureSize >> 16) & 255,
      (pictureSize >> 8) & 255,
      pictureSize & 255,
    ]);
    final suffix = Uint8List.fromList([
      0x84,
      (tag.length >> 16) & 255,
      (tag.length >> 8) & 255,
      tag.length & 255,
      ...tag,
    ]);
    final reads = <({int offset, int length})>[];
    final source = RangeSource(
      size: prefix.length + pictureSize + suffix.length,
      read: (offset, length) async {
        reads.add((offset: offset, length: length));
        final result = Uint8List(length);
        for (var i = 0; i < length; i++) {
          final at = offset + i;
          if (at < prefix.length) result[i] = prefix[at];
          if (at >= prefix.length + pictureSize) {
            result[i] = suffix[at - prefix.length - pictureSize];
          }
        }
        return result;
      },
    );
    final info = await readMusicMetadata(source);
    expect(info.title, 'Song');
    expect(info.artist, 'Artist');
    expect(reads.fold<int>(0, (sum, r) => sum + r.length), lessThan(1024));
    expect(reads.any((r) => r.offset == prefix.length + pictureSize), isTrue);
  });
  test('Ogg Opus comments from the header packet', () async {
    final packet = [
      ...ascii.encode('OpusTags'),
      ...comments(['TITLE=Opus song', 'ARTIST=Artist']),
    ];
    final head = Uint8List(27);
    head.setRange(0, 4, ascii.encode('OggS'));
    head[26] = 1;
    final data = Uint8List.fromList([...head, packet.length, ...packet]);
    expect((await readMusicMetadata(of(data))).title, 'Opus song');
  });
  test(
    'M4A nested metadata is read from moov without decoding audio',
    () async {
      final tags = box(
        'moov',
        box(
          'udta',
          box('meta', [
            0,
            0,
            0,
            0,
            ...box('ilst', [
              ...box(
                '©nam',
                box('data', [
                  ...be32(1),
                  ...be32(0),
                  ...utf8.encode('M4A title'),
                ]),
              ),
              ...box(
                '©ART',
                box('data', [
                  ...be32(1),
                  ...be32(0),
                  ...utf8.encode('Исполнитель'),
                ]),
              ),
              ...box(
                'trkn',
                box('data', [...be32(0), ...be32(0), 0, 0, 0, 4, 0, 12, 0, 0]),
              ),
            ]),
          ]),
        ),
      );
      final data = Uint8List.fromList([
        ...box('ftyp', ascii.encode('M4A ')),
        ...box('mdat', List.filled(100, 0)),
        ...tags,
      ]);
      final info = await readMusicMetadata(of(data));
      expect(info.title, 'M4A title');
      expect(info.artist, 'Исполнитель');
      expect(info.track, '4');
    },
  );
  test('WAV INFO tags and odd-length alignment', () async {
    List<int> chunk(String type, List<int> bytes) => [
      ...ascii.encode(type),
      ...le32(bytes.length),
      ...bytes,
      if (bytes.length.isOdd) 0,
    ];
    final info = chunk('LIST', [
      ...ascii.encode('INFO'),
      ...chunk('INAM', ascii.encode('WAV title')),
      ...chunk('IART', ascii.encode('Artist')),
    ]);
    final body = [
      ...ascii.encode('WAVE'),
      ...chunk('data', [0, 0, 0, 0]),
      ...info,
    ];
    final data = Uint8List.fromList([
      ...ascii.encode('RIFF'),
      ...le32(body.length),
      ...body,
    ]);
    final metadata = await readMusicMetadata(of(data));
    expect(metadata.title, 'WAV title');
    expect(metadata.artist, 'Artist');
  });
  test('oversized or retired tags are never drained', () async {
    final header = Uint8List.fromList([
      ...ascii.encode('ID3'),
      4,
      0,
      0,
      127,
      127,
      127,
      127,
      0,
      0,
    ]);
    var bytes = 0;
    final source = RangeSource(
      size: 100000000,
      read: (offset, length) async {
        bytes += length;
        return offset == 0 ? header : Uint8List(length);
      },
    );
    expect((await readMusicMetadata(source)).isEmpty, isTrue);
    expect(bytes, lessThan(512));
    bytes = 0;
    expect(
      (await readMusicMetadata(source, cancelled: () => true)).isEmpty,
      isTrue,
    );
    expect(bytes, 0);
  });
}
