import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/transport/nostr_group_content.dart';
import 'package:xveil/data/transport/wire_envelope.dart';

void main() {
  final requester = NodeId.fromHex('aa' * 32);
  final holder = NodeId.fromHex('bb' * 32);
  final cid = 'cc' * 32;
  final gid = 'dd' * 32;
  final now = DateTime.now().millisecondsSinceEpoch;
  late NostrGroupRequests requests;
  setUp(() => requests = NostrGroupRequests(requester, holder));

  WireEnvelope request({
    int? ts,
    String? nonce,
    Map<String, Object> extra = const {},
  }) {
    final n = nonce ?? '11' * 12;
    return WireEnvelope.groupContentRequest(
      jsonEncode({
        'gid': gid,
        'cid': cid,
        'req': requester.hex,
        'n': n,
        'ts': ts ?? now,
        'chid': 'ef' * 32,
        'cep': 1,
        'sig': 'AQ==',
        ...extra,
      }),
    ).withFrameId('gcr:$gid:$cid:$n:${holder.hex}');
  }

  test(
    'only fresh requests for this requester, content and holder qualify',
    () {
      final frame = request();
      for (final invalid in [
        request(ts: now - 660000),
        request(ts: now + 120000),
        request(nonce: 'short'),
        request(extra: {'req': holder.hex}),
        request(extra: {'cid': gid}),
        request(extra: {'sig': ''}),
        request(extra: {'cep': 0}),
        request(extra: {'data': 'extra'}),
        frame.withFrameId(frame.frameId!.replaceAll(holder.hex, requester.hex)),
        const WireEnvelope.groupContentRequest('{').withFrameId(frame.frameId!),
      ]) {
        expect(requests.admit(invalid), isNull);
      }
      expect(requests.active(frame.frameId!), isFalse);
      expect(requests.admit(frame), frame.frameId);
      expect(requests.admit(request(ts: now + 1)), isNull);
    },
  );

  test(
    'the reference strips previews and requires the exact request on receipt',
    () {
      final frame = request();
      final live = groupContentManifestEnvelope(
        jsonEncode({
          'id': cid,
          'name': 'demo',
          'size': 300,
          'th': 'preview',
          'ph': ['hash'],
        }),
      );
      expect(requests.reference(live, sending: true), isNull);
      requests.admit(frame);
      final ref = requests.reference(live, sending: true)!;
      expect(jsonDecode(ref.body), {
        'ref': 1,
        'id': cid,
        'name': 'demo',
        'size': 300,
      });
      expect(ref.frameId, frame.frameId);
      expect(requests.reference(ref, sending: false), isNotNull);
      for (final invalid in [
        live.withFrameId(frame.frameId!),
        ref.withFrameId(request(nonce: '22' * 12).frameId!),
        groupContentManifestEnvelope(
          ref.body.replaceAll(cid, gid),
        ).withFrameId(frame.frameId!),
      ]) {
        expect(requests.reference(invalid, sending: false), isNull);
      }
    },
  );

  test('a contact retains at most 128 request ids', () {
    for (var i = 0; i <= 128; i++) {
      final frame = request(nonce: i.toRadixString(16).padLeft(24, '0'));
      expect(requests.admit(frame), frame.frameId);
    }
    expect(requests.active(request(nonce: '0' * 24).frameId!), isFalse);
  });
}
