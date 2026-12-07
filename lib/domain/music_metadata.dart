import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'range_source.dart';

/// Local presentation metadata, never a reason to trust a path or content ID.
class MusicMetadata {
  const MusicMetadata({
    this.title,
    this.artist,
    this.album,
    this.genre,
    this.track,
  });
  final String? title, artist, album, genre, track;
  bool get isEmpty =>
      title == null &&
      artist == null &&
      album == null &&
      genre == null &&
      track == null;

  static String? clean(Object? value) {
    if (value is! String) return null;
    final text = value
        .split('\u0000')
        .first
        .replaceAll(
          RegExp(r'[\x01-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]'),
          ' ',
        )
        .trim();
    if (text.isEmpty) return null;
    return String.fromCharCodes(text.runes.take(256));
  }

  factory MusicMetadata.fromJson(Map<dynamic, dynamic> map) => MusicMetadata(
    title: clean(map['title']),
    artist: clean(map['artist']),
    album: clean(map['album']),
    genre: clean(map['genre']),
    track: clean(map['track']),
  );

  Map<String, String> toJson() => {
    'title': ?title,
    'artist': ?artist,
    'album': ?album,
    'genre': ?genre,
    'track': ?track,
  };

  bool matches(String needle) => [
    title,
    artist,
    album,
    genre,
    track,
  ].any((value) => value?.toLowerCase().contains(needle) ?? false);
}

const maxMusicTagBytes = 1024 * 1024;
const _maxFields = 256;

bool _has(Uint8List data, int offset, String text) =>
    offset >= 0 &&
    offset + text.length <= data.length &&
    List.generate(
      text.length,
      (i) => data[offset + i] == text.codeUnitAt(i),
    ).every((e) => e);

String _latin(Uint8List bytes, int start, int end) =>
    latin1.decode(Uint8List.sublistView(bytes, start, end));
int _u32(Uint8List bytes, int offset, [Endian endian = Endian.big]) =>
    ByteData.sublistView(bytes).getUint32(offset, endian);
int? _sync(Uint8List bytes, int start) {
  var value = 0;
  for (var i = 0; i < 4; i++) {
    final b = bytes[start + i];
    if (b >= 128) return null;
    value = (value << 7) | b;
  }
  return value;
}

String? _id3Text(Uint8List data) {
  if (data.length < 2 || data.length > 4096) return null;
  try {
    final encoding = data[0];
    final bytes = Uint8List.sublistView(data, 1);
    if (encoding == 0) return MusicMetadata.clean(latin1.decode(bytes));
    if (encoding == 3) return MusicMetadata.clean(utf8.decode(bytes));
    if (encoding != 1 && encoding != 2) return null;
    var offset = 0;
    var endian = Endian.big;
    if (encoding == 1) {
      if (bytes.length < 2) return null;
      if (bytes[0] == 0xff && bytes[1] == 0xfe) {
        endian = Endian.little;
      } else if (bytes[0] != 0xfe || bytes[1] != 0xff) {
        return null;
      }
      offset = 2;
    }
    if ((bytes.length - offset).isOdd) return null;
    final view = ByteData.sublistView(bytes);
    final units = <int>[];
    while (offset + 2 <= bytes.length) {
      final unit = view.getUint16(offset, endian);
      if (unit == 0) break;
      units.add(unit);
      offset += 2;
    }
    return MusicMetadata.clean(String.fromCharCodes(units));
  } catch (_) {
    return null;
  }
}

void _put(Map<String, String> values, String? field, Object? value) {
  if (field == null || values.containsKey(field)) return;
  final cleaned = MusicMetadata.clean(value);
  if (cleaned != null) values[field] = cleaned;
}

const _id3Fields = {
  'TIT2': 'title',
  'TPE1': 'artist',
  'TALB': 'album',
  'TCON': 'genre',
  'TRCK': 'track',
  'TT2': 'title',
  'TP1': 'artist',
  'TAL': 'album',
  'TCO': 'genre',
  'TRK': 'track',
};

void _id3(Uint8List data, Map<String, String> values) {
  if (data.length < 10 || !_has(data, 0, 'ID3')) return;
  final version = data[3];
  if (version < 2 || version > 4 || (data[5] & 0x80) != 0) return;
  if (version == 2 && (data[5] & 0x40) != 0) return;
  final length = _sync(data, 6);
  if (length == null || length > data.length - 10) return;
  final end = 10 + length;
  var offset = 10;
  if (version >= 3 && (data[5] & 0x40) != 0) {
    if (offset + 4 > end) return;
    final extended = version == 4
        ? _sync(data, offset)
        : _u32(data, offset) + 4;
    if (extended == null || extended < 4 || extended > end - offset) return;
    offset += extended;
  }
  final frameHeader = version == 2 ? 6 : 10;
  for (var i = 0; i < _maxFields && offset + frameHeader <= end; i++) {
    if (data[offset] == 0) break;
    final field =
        _id3Fields[_latin(data, offset, offset + (version == 2 ? 3 : 4))];
    final int? size = version == 2
        ? (data[offset + 3] << 16) | (data[offset + 4] << 8) | data[offset + 5]
        : version == 4
        ? _sync(data, offset + 4)
        : _u32(data, offset + 4);
    // Skip frames with compression, encryption, grouping or unsynchronization.
    final plain = version == 2 || data[offset + 9] == 0;
    offset += frameHeader;
    if (size == null || size <= 0 || size > end - offset) break;
    if (field != null && plain && size <= 4096) {
      _put(
        values,
        field,
        _id3Text(Uint8List.sublistView(data, offset, offset + size)),
      );
    }
    offset += size;
  }
}

void _id3v1(Uint8List data, Map<String, String> values) {
  if (data.length != 128 || !_has(data, 0, 'TAG')) return;
  _put(values, 'title', _latin(data, 3, 33));
  _put(values, 'artist', _latin(data, 33, 63));
  _put(values, 'album', _latin(data, 63, 93));
  if (data[125] == 0 && data[126] != 0) _put(values, 'track', '${data[126]}');
}

void _comments(Uint8List data, int offset, Map<String, String> values) {
  if (offset + 4 > data.length) return;
  final vendor = _u32(data, offset, Endian.little);
  offset += 4;
  if (vendor > data.length - offset - 4) return;
  offset += vendor;
  final count = _u32(data, offset, Endian.little);
  offset += 4;
  for (
    var i = 0;
    i < count && i < _maxFields && offset + 4 <= data.length;
    i++
  ) {
    final size = _u32(data, offset, Endian.little);
    offset += 4;
    if (size > data.length - offset) return;
    if (size <= 4096) {
      try {
        final entry = utf8.decode(
          Uint8List.sublistView(data, offset, offset + size),
        );
        final eq = entry.indexOf('=');
        if (eq > 0) {
          final key = switch (entry.substring(0, eq).toUpperCase()) {
            'TITLE' => 'title',
            'ARTIST' => 'artist',
            'ALBUM' => 'album',
            'GENRE' => 'genre',
            'TRACKNUMBER' => 'track',
            _ => null,
          };
          _put(values, key, entry.substring(eq + 1));
        }
      } catch (_) {}
    }
    offset += size;
  }
}

Future<void> _ogg(
  Future<Uint8List?> Function(int offset, int length) read,
  int size,
  Map<String, String> values,
) async {
  var offset = 0;
  final packet = BytesBuilder(copy: false);
  var seen = 0;
  int? serial;
  for (var page = 0; page < 64 && offset + 27 <= size; page++) {
    final header = await read(offset, 27);
    if (header == null || !_has(header, 0, 'OggS') || header[4] != 0) return;
    final nextSerial = _u32(header, 14, Endian.little);
    serial ??= nextSerial;
    if (serial != nextSerial) return;
    final count = header[26];
    if (count == 0) return;
    final lacing = await read(offset + 27, count);
    if (lacing == null) return;
    offset += 27 + count;
    var bodyLength = 0, prospective = seen;
    for (final length in lacing) {
      bodyLength += length;
      if (length < 255 && ++prospective >= 3) break;
    }
    if (bodyLength > size - offset ||
        packet.length + bodyLength > maxMusicTagBytes) {
      return;
    }
    final body = bodyLength == 0
        ? Uint8List(0)
        : await read(offset, bodyLength);
    if (body == null) return;
    var at = 0;
    for (final length in lacing) {
      if (at + length > body.length) return;
      if (length > 0) packet.add(Uint8List.sublistView(body, at, at + length));
      at += length;
      if (length < 255) {
        final bytes = packet.takeBytes();
        seen++;
        if (_has(bytes, 0, 'OpusTags')) {
          _comments(bytes, 8, values);
          return;
        }
        if (bytes.isNotEmpty && bytes[0] == 3 && _has(bytes, 1, 'vorbis')) {
          _comments(bytes, 7, values);
          return;
        }
        if (seen >= 3) return;
      }
    }
    offset += bodyLength;
  }
}

/// Reads only bounded tag blocks, skips large cover/audio blocks by offset.
/// No plaintext file is created; any error simply leaves the filename usable.
Future<MusicMetadata> readMusicMetadata(
  RangeSource source, {
  bool Function()? cancelled,
}) async {
  final values = <String, String>{};
  var remaining = maxMusicTagBytes + 4096;
  final clock = Stopwatch()..start();
  const deadline = Duration(seconds: 3);
  Future<Uint8List?> read(int offset, int length) async {
    if (offset < 0 ||
        length <= 0 ||
        length > remaining ||
        offset > source.size - length) {
      return null;
    }
    final left = deadline - clock.elapsed;
    if (cancelled?.call() == true || left <= Duration.zero) return null;
    remaining -= length;
    final bytes = await source.read(offset, length).timeout(left);
    if (cancelled?.call() == true) return null;
    return bytes?.length == length ? bytes : null;
  }

  try {
    if (source.size < 4) return const MusicMetadata();
    final header = await read(0, source.size < 12 ? source.size : 12);
    if (header == null) return const MusicMetadata();
    if (_has(header, 0, 'ID3') && header.length >= 10) {
      final length = _sync(header, 6);
      if (length != null && length <= maxMusicTagBytes - 10) {
        final tag = await read(0, length + 10);
        if (tag != null) _id3(tag, values);
      }
    } else if (_has(header, 0, 'fLaC')) {
      var offset = 4;
      for (var block = 0; block < _maxFields; block++) {
        final h = await read(offset, 4);
        if (h == null) break;
        final type = h[0] & 0x7f;
        final length = (h[1] << 16) | (h[2] << 8) | h[3];
        offset += 4;
        if (length > source.size - offset) break;
        if (type == 4) {
          final tag = await read(offset, length);
          if (tag != null) _comments(tag, 0, values);
          break;
        }
        if ((h[0] & 0x80) != 0) break;
        offset += length;
      }
    } else if (_has(header, 0, 'OggS')) {
      await _ogg(read, source.size, values);
    } else if (_has(header, 0, 'RIFF') && _has(header, 8, 'WAVE')) {
      var offset = 12;
      for (var i = 0; i < _maxFields; i++) {
        final h = await read(offset, 8);
        if (h == null) break;
        final size = _u32(h, 4, Endian.little);
        offset += 8;
        if (size > source.size - offset) break;
        if (_has(h, 0, 'LIST') && size >= 4) {
          final kind = await read(offset, 4);
          if (kind != null && _has(kind, 0, 'INFO')) {
            final data = await read(offset, size);
            if (data != null) {
              var at = 4;
              for (var j = 0; j < _maxFields && at + 8 <= data.length; j++) {
                final field = const {
                  'INAM': 'title',
                  'IART': 'artist',
                  'IPRD': 'album',
                  'IGNR': 'genre',
                  'ITRK': 'track',
                }[_latin(data, at, at + 4)];
                final n = _u32(data, at + 4, Endian.little);
                at += 8;
                if (n > data.length - at) break;
                if (field != null && n <= 4096) {
                  _put(values, field, _latin(data, at, at + n));
                }
                at += n + (n & 1);
              }
            }
            break;
          }
        }
        offset += size + (size & 1);
      }
    } else if (_has(header, 4, 'ftyp')) {
      // ISO BMFF / Apple metadata: walk container headers and only read the
      // small textual data atoms, even when moov follows gigabytes of mdat.
      var boxes = 0;
      Future<void> walk(int start, int end, int depth, String parent) async {
        var offset = start;
        while (offset + 8 <= end && boxes++ < 512 && depth < 6) {
          final h = await read(offset, 8);
          if (h == null) return;
          var size = _u32(h, 0), headerSize = 8;
          final kind = _latin(h, 4, 8);
          if (size == 1) {
            final extended = await read(offset + 8, 8);
            if (extended == null) return;
            size = ByteData.sublistView(extended).getUint64(0);
            headerSize = 16;
          } else if (size == 0) {
            size = end - offset;
          }
          if (size < headerSize || size > end - offset) return;
          final body = offset + headerSize, next = offset + size;
          const fields = {
            '©nam': 'title',
            '©ART': 'artist',
            'aART': 'artist',
            '©alb': 'album',
            '©gen': 'genre',
            'trkn': 'track',
          };
          if ((parent == '' && kind == 'moov') ||
              (parent == 'moov' && kind == 'udta') ||
              ((parent == 'moov' || parent == 'udta') && kind == 'meta') ||
              (parent == 'meta' && kind == 'ilst') ||
              (parent == 'ilst' && fields.containsKey(kind))) {
            final child = body + (kind == 'meta' ? 4 : 0);
            if (child <= next) await walk(child, next, depth + 1, kind);
          } else if (kind == 'data' &&
              fields.containsKey(parent) &&
              next - body >= 8 &&
              next - body <= 4104) {
            final data = await read(body, next - body);
            if (data != null) {
              final type = _u32(data, 0) & 0xffffff;
              if (type == 1) {
                try {
                  _put(
                    values,
                    fields[parent],
                    utf8.decode(Uint8List.sublistView(data, 8)),
                  );
                } catch (_) {}
              } else if (parent == 'trkn' && type == 0 && data.length >= 12) {
                final track = ByteData.sublistView(data).getUint16(10);
                if (track > 0) _put(values, 'track', '$track');
              }
            }
          }
          offset = next;
        }
      }

      await walk(0, source.size, 0, '');
    }
    // A legacy ID3v1 footer is only a fallback for an MP3-like source.
    if (values.length < 5 &&
        source.size >= 128 &&
        (_has(header, 0, 'ID3') || header[0] == 0xff)) {
      final tail = await read(source.size - 128, 128);
      if (tail != null) _id3v1(tail, values);
    }
  } catch (_) {
    // Tags never determine whether usable audio can be imported.
  }
  return MusicMetadata.fromJson(values);
}
