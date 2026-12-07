import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/domain/media_subtitles.dart';

Uint8List bytes(String value) => Uint8List.fromList(utf8.encode(value));

void main() {
  test('SubRip captions follow exact time, including overlaps and seeks', () {
    final track = MediaSubtitleTrack.parse(
      'English.srt',
      bytes(
        '2\r\n00:00:03,000 --> 00:00:05,000\r\n<i>two</i>\r\n\r\n'
        '1\r\n00:00:01,000 --> 00:00:04,000\r\none\r\nline\r\n',
      ),
    );
    expect(track.textAt(999), '');
    expect(track.textAt(1000), 'one\nline');
    expect(track.textAt(3000), 'one\nline\ntwo');
    expect(track.textAt(4000), 'two');
    expect(track.textAt(5000), '');
    expect(track.textAt(1500), 'one\nline');
  });

  test(
    'WebVTT allows identifiers and cue settings but not executable markup',
    () {
      final track = MediaSubtitleTrack.parse(
        'Français.vtt',
        bytes(
          '\uFEFFWEBVTT\n\nNOTE a comment\nhello\n\n'
          'caption-1\n00:01.500 --> 00:03.000 align:start\n'
          '<v Alice>bonjour &amp; salut\n\n'
          'STYLE\n::cue { color: red }\n',
        ),
      );
      expect(track.textAt(1500), 'bonjour & salut');
      expect(track.textAt(3000), '');
    },
  );

  test(
    'invalid and oversized captions are rejected, not partially applied',
    () {
      for (final text in [
        '1\n00:00:05,000 --> 00:00:01,000\nbackwards',
        '1\n00:00:00,000 --> 00:00:01,000\nvalid\n\n2\nbad\ninvalid',
        '1\n00:99:00,000 --> 00:99:01,000\nout of range',
        'no timing',
      ]) {
        expect(
          () => MediaSubtitleTrack.parse('x.srt', bytes(text)),
          throwsFormatException,
        );
      }
      expect(
        () => MediaSubtitleTrack.parse('x.vtt', bytes('missing header')),
        throwsFormatException,
      );
      expect(
        () => MediaSubtitleTrack.parse(
          'x.srt',
          Uint8List(maxMediaSubtitleBytes + 1),
        ),
        throwsFormatException,
      );
      expect(
        () => MediaSubtitleTrack.parse('x.srt', Uint8List.fromList([255])),
        throwsFormatException,
      );
    },
  );

  test('a long-lived cue survives short intervening cues', () {
    final track = MediaSubtitleTrack(
      label: 'x',
      cues: [
        const MediaSubtitleCue(0, 10000, 'long'),
        for (var i = 1; i < 9; i++)
          MediaSubtitleCue(i * 1000, i * 1000 + 100, 'short'),
      ],
    );
    expect(track.textAt(9000), 'long');
  });
}
