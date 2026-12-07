import 'dart:convert';
import 'dart:typed_data';

/// Bounded, plaintext-only captions. No markup, URLs, fonts or scripts are
/// executed. This representation works with either playback engine.
const int maxMediaSubtitleBytes = 2 * 1024 * 1024;
const int maxMediaSubtitleCues = 20000;
const int _maxCueText = 4096;

class MediaSubtitleCue {
  const MediaSubtitleCue(this.startMs, this.endMs, this.text);
  final int startMs, endMs;
  final String text;
}

class MediaSubtitleTrack {
  MediaSubtitleTrack({
    required this.label,
    required Iterable<MediaSubtitleCue> cues,
  }) : cues = List.unmodifiable(
         cues.toList()..sort((a, b) => a.startMs.compareTo(b.startMs)),
       ) {
    if (this.cues.isEmpty ||
        this.cues.length > maxMediaSubtitleCues ||
        this.cues.any(
          (c) =>
              c.startMs < 0 ||
              c.endMs <= c.startMs ||
              c.text.isEmpty ||
              c.text.length > _maxCueText,
        )) {
      throw const FormatException('invalid caption track');
    }
    var end = 0;
    _prefixEnd = List.unmodifiable([
      for (final cue in this.cues) end = cue.endMs > end ? cue.endMs : end,
    ]);
  }

  final String label;
  final List<MediaSubtitleCue> cues;
  late final List<int> _prefixEnd;

  /// Overlapping cues are allowed. Bound the number and size shown at once so
  /// a dense or malformed track cannot cover the entire player surface.
  String textAt(int positionMs) {
    var lo = 0;
    var hi = cues.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (cues[mid].startMs <= positionMs) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final active = <String>[];
    for (var i = lo - 1; i >= 0 && _prefixEnd[i] > positionMs; i--) {
      final cue = cues[i];
      if (cue.endMs > positionMs) {
        active.add(cue.text);
        if (active.length == 4) break;
      }
    }
    return active.reversed.join('\n');
  }

  /// SRT and WebVTT are local, interoperable textual subtitle formats.
  /// Invalid or oversized input is refused rather than partially activated.
  static MediaSubtitleTrack parse(String name, Uint8List bytes) {
    if (bytes.isEmpty || bytes.length > maxMediaSubtitleBytes) {
      throw const FormatException('caption size');
    }
    final text = utf8
        .decode(bytes)
        .replaceFirst(RegExp(r'^\uFEFF'), '')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');
    final webVtt =
        text.startsWith('WEBVTT') &&
        (text.length == 6 || ' \t\n'.contains(text[6]));
    if (!webVtt && name.toLowerCase().endsWith('.vtt')) {
      throw const FormatException('WebVTT header missing');
    }
    final blocks = text.split(RegExp(r'\n[ \t]*\n'));
    final cues = <MediaSubtitleCue>[];
    for (var i = webVtt ? 1 : 0; i < blocks.length; i++) {
      final block = blocks[i].trim();
      if (block.isEmpty) continue;
      final lines = block.split('\n');
      if (webVtt &&
          (lines.first == 'STYLE' ||
              lines.first == 'REGION' ||
              lines.first == 'NOTE' ||
              lines.first.startsWith('NOTE '))) {
        continue;
      }
      final timeIndex = lines.first.contains('-->') ? 0 : 1;
      if (timeIndex >= lines.length - 1) {
        throw const FormatException('caption cue');
      }
      final timing = lines[timeIndex].split('-->');
      if (timing.length != 2) throw const FormatException('caption timing');
      final start = _parseTime(timing.first.trim());
      final end = _parseTime(timing.last.trim().split(RegExp(r'\s+')).first);
      final plain = lines
          .skip(timeIndex + 1)
          .join('\n')
          .replaceAll(RegExp(r'<[^>\n]{1,200}>'), '')
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>')
          .replaceAll('&amp;', '&')
          .trim();
      if (plain.isEmpty) continue;
      if (start < 0 ||
          end <= start ||
          plain.length > _maxCueText ||
          cues.length >= maxMediaSubtitleCues) {
        throw const FormatException('caption bounds');
      }
      cues.add(MediaSubtitleCue(start, end, plain));
    }
    return MediaSubtitleTrack(label: name, cues: cues);
  }

  static int _parseTime(String input) {
    final match = RegExp(
      r'^(?:(\d{1,3}):)?(\d{2}):(\d{2})[.,](\d{3})$',
    ).firstMatch(input);
    if (match == null) throw const FormatException('caption timestamp');
    final hours = int.parse(match[1] ?? '0');
    final minutes = int.parse(match[2]!);
    final seconds = int.parse(match[3]!);
    if (hours > 168 || minutes > 59 || seconds > 59) {
      throw const FormatException('caption timestamp bounds');
    }
    return ((hours * 60 + minutes) * 60 + seconds) * 1000 +
        int.parse(match[4]!);
  }
}

/// A caption choice can be a loaded local track or metadata for a signed
/// remote subtitle. The latter is fetched only when the viewer selects it.
class MediaSubtitleOption {
  const MediaSubtitleOption({required this.label, required this.load});
  factory MediaSubtitleOption.loaded(MediaSubtitleTrack track) =>
      MediaSubtitleOption(label: track.label, load: (_) async => track);

  final String label;
  final Future<MediaSubtitleTrack?> Function(Future<void> cancelled) load;
}
