import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/browser_call_signal.dart';
import 'package:xveil/features/chat/browser_call_page.dart';

void main() {
  test('embedded call controls follow the app language', () {
    const calls = 'import { assemble, splitSdp } from "./rtc-wire.js";';
    for (final language in ['en', 'ru']) {
      final page = browserCallPage('', calls, locale: language);
      expect(page, contains('<html lang="$language">'));
    }
  });

  const ring = {
    'v': 1,
    'id': 'ffbbaacc-0101-4100-8000-010203040506',
    'k': 'ring',
    'video': false,
  };
  const token = 'abcdabcd-0101-4100-8000-010203040506';
  Uint8List frame(Map extra) =>
      utf8.encode(jsonEncode({'t': 0x5856, 'b': jsonEncode(ring), ...extra}));
  test('legacy and v2 WebRTC packets never fall back to chat text', () {
    for (final extra in [
      {},
      {'v': 2},
      {'v': 2, 'fid': 'replay'},
    ]) {
      final bytes = frame(extra);
      expect(WireEnvelope.decode(bytes).kind, WireKind.unknown);
      expect(BrowserCallSignal.tryDecode(bytes) != null, extra.length == 1);
    }
    expect(
      WireEnvelope.decode(utf8.encode('ordinary text')).body,
      'ordinary text',
    );
  });
  test('challenge and SDP fragments round trip without sender claims', () {
    for (final k in [
      'ring',
      'end',
      'check',
      'live',
      'accept',
      'offer',
      'answer',
    ]) {
      final signal = BrowserCallSignal.tryParse(
        jsonEncode({
          ...ring,
          'k': k,
          'token': token,
          'sender': 'untrusted',
          'part': 0,
          'total': 2,
          'data': 'A' * 2400,
        }),
      )!;
      final parsed = BrowserCallSignal.tryDecode(signal.encode())!;
      expect(parsed.kind, k);
      expect(parsed.body, signal.body);
      expect(parsed.body, isNot(contains('sender')));
    }
  });
  test(
    'malformed challenges, excessive parts and short intermediate chunks fail',
    () {
      final offer = {
        ...ring,
        'k': 'offer',
        'token': token,
        'part': 0,
        'total': 1,
        'data': 'AAAA',
      };
      for (final extra in [
        {'id': 'bogus'},
        {'token': null},
        {'part': -1},
        {'part': 1},
        {'total': 13},
        {'total': 2},
        {'total': 2, 'data': 'A' * 2399 + '='},
        {'data': 'A' * 2404},
        {'data': 'AA=A'},
        {'k': 'check', 'token': ''},
      ]) {
        expect(
          BrowserCallSignal.tryParse(jsonEncode({...offer, ...extra})),
          isNull,
        );
      }
      expect(BrowserCallSignal.tryDecode(Uint8List(4097)), isNull);
    },
  );
}
