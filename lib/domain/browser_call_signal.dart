import 'dart:convert';
import 'dart:typed_data';

/// WebRTC signaling is deliberately outside WireKind's ordinal range.
/// Only the encrypted, live conversation can supply the sender identity.
final class BrowserCallSignal {
  static const wireKind = 0x5856;
  static final _uuid = RegExp(r'^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$');
  static final _chunk = RegExp(r'^[a-zA-Z0-9+/]+={0,2}$');

  BrowserCallSignal._(
    this.id,
    this.kind, {
    this.video,
    this.probe = false,
    this.token,
    this.part,
    this.total,
    this.data,
  });
  final String id;
  final String kind;
  final bool? video;
  final bool probe;
  final String? token;
  final int? part, total;
  final String? data;

  String get body => jsonEncode({
    'v': 1,
    'id': id,
    'k': kind,
    if (video != null) 'video': video,
    if (probe) 'probe': true,
    if (token != null) 'token': token,
    if (data != null) ...{'data': data, 'part': part, 'total': total},
  });

  Uint8List encode() =>
      utf8.encode(jsonEncode({'t': wireKind, 'v': 2, 'b': body}));

  // Existing web clients answer a ring with a challenge and remain silent
  // until they receive "live". Native clients leave probes to their call FSM.
  factory BrowserCallSignal.probe(String id, bool video) =>
      BrowserCallSignal._(id, 'ring', video: video, probe: true);

  BrowserCallSignal get end => BrowserCallSignal._(id, 'end');

  static BrowserCallSignal? tryDecode(Uint8List bytes) {
    if (bytes.length > 4096) return null;
    try {
      final frame = jsonDecode(utf8.decode(bytes));
      if (frame is Map &&
          frame.length == 3 &&
          frame['v'] == 2 &&
          frame['t'] == wireKind &&
          frame['b'] is String) {
        return tryParse(frame['b'] as String);
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  static BrowserCallSignal? tryParse(String text) {
    if (text.length > 2750) return null;
    final Object? m;
    try {
      m = jsonDecode(text);
    } on FormatException {
      return null;
    }
    if (m is! Map || m['v'] != 1) return null;
    final id = m['id'], k = m['k'], token = m['token'], video = m['video'];
    if (id is! String || !_uuid.hasMatch(id) || k is! String) return null;
    if (k == 'ring' && video is bool) {
      return BrowserCallSignal._(id, k, video: video, probe: m['probe'] == true);
    }
    if (k == 'end' && !m.containsKey('token')) {
      return BrowserCallSignal._(id, k);
    }
    if (token is! String || !_uuid.hasMatch(token)) return null;
    if (const {'check', 'live', 'accept', 'end'}.contains(k)) {
      return BrowserCallSignal._(id, k, token: token);
    }
    final part = m['part'], total = m['total'], data = m['data'];
    if ((k != 'offer' && k != 'answer') ||
        total is! int ||
        total < 1 ||
        total > 12 ||
        part is! int ||
        part < 0 ||
        part >= total ||
        data is! String ||
        data.length > 2400 ||
        data.length % 4 != 0 ||
        !_chunk.hasMatch(data) ||
        (part < total - 1 && (data.length != 2400 || data.contains('=')))) {
      return null;
    }
    return BrowserCallSignal._(
      id,
      k,
      token: token,
      part: part,
      total: total,
      data: data,
    );
  }
}
