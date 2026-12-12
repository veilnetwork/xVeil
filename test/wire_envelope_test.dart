import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/inline_custom_emoji.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/domain/space_recommendation.dart';

void main() {
  test('own-device history is appended after the existing avatar frame', () {
    expect(WireKind.profileAvatar.index, 51);
    expect(WireKind.deviceHistory.index, 52);
    const frame = WireEnvelope.deviceHistory('{"v":1,"q":{"op":"list"}}');
    final wire = jsonDecode(utf8.decode(frame.encode())) as Map;
    expect(wire['v'], 2);
    expect(WireEnvelope.decode(frame.encode()).kind, WireKind.deviceHistory);
    expect(WireEnvelope.decode(frame.encode()).body, frame.body);
  });

  test('each kind round-trips through encode/decode', () {
    for (final env in [
      const WireEnvelope.request('hi, can we connect?'),
      const WireEnvelope.accept(),
      const WireEnvelope.message('hello'),
    ]) {
      final out = WireEnvelope.decode(env.encode());
      expect(out.kind, env.kind);
      expect(out.body, env.body);
    }
  });

  test('signature request/response round-trip (attestation feature)', () {
    final req = WireEnvelope.decode(
      const WireEnvelope.signRequest('m-42', 'the disputed text').encode(),
    );
    expect(req.kind, WireKind.signRequest);
    expect(req.id, 'm-42'); // msgId
    expect(req.body, 'the disputed text');

    final resp = WireEnvelope.decode(
      const WireEnvelope.signResponse('{"mid":"m-42","refused":true}').encode(),
    );
    expect(resp.kind, WireKind.signResponse);
    expect(resp.body, '{"mid":"m-42","refused":true}');
  });

  test('Space invitation and explicit decision use distinct v2 frames', () {
    final invite = WireEnvelope.decode(
      const WireEnvelope.spaceInvite('{"v":1,"id":"proposal"}').encode(),
    );
    final decision = WireEnvelope.decode(
      const WireEnvelope.spaceInviteDecision(
        '{"v":1,"id":"proposal","accepted":true}',
      ).encode(),
    );
    expect(invite.kind, WireKind.spaceInvite);
    expect(decision.kind, WireKind.spaceInviteDecision);
    expect(invite.body, contains('proposal'));
    expect(decision.body, contains('accepted'));
  });

  test('public Space join request and decision use distinct v2 frames', () {
    final request = WireEnvelope.decode(
      const WireEnvelope.spaceJoinRequest('{"v":1,"id":"request"}').encode(),
    );
    final decision = WireEnvelope.decode(
      const WireEnvelope.spaceJoinDecision(
        '{"v":1,"id":"request","accepted":true}',
      ).encode(),
    );
    expect(request.kind, WireKind.spaceJoinRequest);
    expect(decision.kind, WireKind.spaceJoinDecision);
  });

  test('Space moderation appeal and decision use distinct v2 frames', () {
    final appeal = WireEnvelope.decode(
      const WireEnvelope.spaceModerationAppeal(
        '{"v":1,"id":"appeal"}',
      ).encode(),
    );
    final decision = WireEnvelope.decode(
      const WireEnvelope.spaceModerationAppealDecision(
        '{"v":1,"id":"appeal","outcome":"rejected"}',
      ).encode(),
    );
    expect(appeal.kind, WireKind.spaceModerationAppeal);
    expect(decision.kind, WireKind.spaceModerationAppealDecision);
  });

  test('Space abuse report and decision are append-only v2 frames', () {
    expect(WireKind.spacePublicMediaGrantRequest.index, 43);
    expect(WireKind.spaceAbuseReport.index, 44);
    expect(WireKind.spaceAbuseReportDecision.index, 45);
    // Moved from 48 when `disappearingSet` was appended before it. That is the
    // sentinel doing its job: every append shifts it, and this line is where a
    // build says out loud how many kinds it knows.
    // And from 49 when `presence` was, and from 50 for `deviceGone`.
    expect(WireKind.deviceLinkFreshness.index, 53);
    expect(WireKind.unknown.index, 54);

    final report = WireEnvelope.decode(
      const WireEnvelope.spaceAbuseReport('{"kind":"report"}').encode(),
    );
    final decision = WireEnvelope.decode(
      const WireEnvelope.spaceAbuseReportDecision(
        '{"kind":"decision"}',
      ).encode(),
    );
    expect(report.kind, WireKind.spaceAbuseReport);
    expect(decision.kind, WireKind.spaceAbuseReportDecision);
  });

  test('asking a contact for models is an append-only live frame', () {
    // Indices pinned like every kind before them: these two ride the wire as
    // numbers, and a later insert anywhere above would make an older peer read
    // an inventory answer as something else entirely.
    expect(WireKind.modelInventoryRequest.index, 46);
    expect(WireKind.modelInventoryOffer.index, 47);

    final ask = WireEnvelope.decode(
      const WireEnvelope.modelInventoryRequest().encode(),
    );
    expect(ask.kind, WireKind.modelInventoryRequest);
    expect(ask.body, isEmpty, reason: 'the question has no parameters');

    final answer = WireEnvelope.decode(
      const WireEnvelope.modelInventoryOffer(
        '[{"kind":"translate","from":"ru","to":"en","bytes":1}]',
      ).encode(),
    );
    expect(answer.kind, WireKind.modelInventoryOffer);
    expect(answer.body, contains('"from":"ru"'));
  });

  test('Space recommendation is a typed forward-compatible frame', () {
    final card = SpaceRecommendationCard(
      campaignId: 'ab' * 32,
      spaceId: NodeId(Uint8List(32)),
      name: 'Public lab',
      description: 'Open community',
      text: 'Recommended by a member',
      joinCode: 'xveil://space/v1#capability',
    );
    final out = WireEnvelope.decode(
      WireEnvelope.spaceRecommendation(
        card,
        id: 'message-id',
        sentAtMs: 123,
        seq: 4,
      ).encode(),
    );
    expect(out.kind, WireKind.spaceRecommendation);
    expect(out.id, 'message-id');
    expect(out.sentAtMs, 123);
    expect(out.seq, 4);
    expect(
      SpaceRecommendationCard.fromJson(jsonDecode(out.body))?.name,
      'Public lab',
    );
  });

  test('a non-envelope payload decodes as a plain message', () {
    final raw = Uint8List.fromList(utf8.encode('legacy plain text'));
    final out = WireEnvelope.decode(raw);
    expect(out.kind, WireKind.message);
    expect(out.body, 'legacy plain text');
  });

  test('malformed bytes do not throw', () {
    final out = WireEnvelope.decode(Uint8List.fromList([0xff, 0x00, 0x10]));
    expect(out.kind, WireKind.message);
  });

  test(
    'the id field round-trips (load-bearing for dedup + no-resurrection)',
    () {
      expect(
        WireEnvelope.decode(
          const WireEnvelope.message('hi', id: 'u-123').encode(),
        ).id,
        'u-123',
      );
      expect(
        WireEnvelope.decode(const WireEnvelope.message('hi').encode()).id,
        isNull,
      );
      // request carries an id too (the greeting-dedup fix relies on this).
      expect(
        WireEnvelope.decode(
          const WireEnvelope.request('hey', id: 'r-9').encode(),
        ).id,
        'r-9',
      );
    },
  );

  test('edit and del round-trip with their id', () {
    final edit = WireEnvelope.decode(
      const WireEnvelope.edit('m1', 'new body').encode(),
    );
    expect(edit.kind, WireKind.edit);
    expect(edit.id, 'm1');
    expect(edit.body, 'new body');
    final del = WireEnvelope.decode(const WireEnvelope.del('m2').encode());
    expect(del.kind, WireKind.del);
    expect(del.id, 'm2');
  });

  test(
    'inline custom emoji round-trip within the auth-deliver frame budget',
    () {
      const body = 'a☺b☺c☺d☺e';
      final emoji = [
        for (final offset in [1, 3, 5, 7])
          InlineCustomEmoji(
            offset: offset,
            dataB64: base64Encode(List<int>.filled(768, offset)),
          ),
      ];
      final wire = WireEnvelope.message(
        body,
        id: '00000000-0000-4000-8000-000000000000',
        sentAtMs: 1784490000000,
        seq: 999999,
        customEmoji: emoji,
      ).encode();
      expect(wire.length, lessThanOrEqualTo(6144));

      final decoded = WireEnvelope.decode(wire);
      expect(decoded.body, body);
      expect(decoded.customEmoji.length, 4);
      expect(decoded.customEmoji.map((e) => e.offset), [1, 3, 5, 7]);
      expect(base64Decode(decoded.customEmoji.last.dataB64).length, 768);
    },
  );

  test(
    'custom emoji edit round-trips and malformed sidecar degrades to text',
    () {
      final emoji = InlineCustomEmoji(
        offset: 2,
        dataB64: base64Encode([1, 2, 3]),
      );
      final edit = WireEnvelope.decode(
        WireEnvelope.edit('m1', 'x ☺ y', seq: 8, customEmoji: [emoji]).encode(),
      );
      expect(edit.customEmoji.single.offset, 2);

      final badJson = jsonEncode({
        't': WireKind.message.index,
        'b': 'plain ☺ fallback',
        'ce': [
          {'o': 0, 'd': emoji.dataB64},
        ],
      });
      final degraded = WireEnvelope.decode(
        Uint8List.fromList(utf8.encode(badJson)),
      );
      expect(degraded.body, 'plain ☺ fallback');
      expect(degraded.customEmoji, isEmpty);
    },
  );

  test('a valid-JSON frame with an out-of-range/wrong-typed kind falls back to '
      'a plain message (no crash, never mis-mapped to a typed kind)', () {
    for (final body in [
      '{"t":999,"b":"x"}', // kind index out of range
      '{"t":-1,"b":"x"}', // negative kind
      '{"t":"nope","b":"x"}', // kind wrong type
      '{"b":"missing the kind"}', // no t
      '{"t":0}', // no b
    ]) {
      final out = WireEnvelope.decode(Uint8List.fromList(utf8.encode(body)));
      expect(
        out.kind,
        WireKind.message,
        reason: 'hostile frame `$body` must not map to a typed kind',
      );
    }
  });

  // Event-log 3c wire additions.

  test('edit and del carry the event seq (gap-fill / convergence)', () {
    final edit = WireEnvelope.decode(
      const WireEnvelope.edit('m1', 'new body', seq: 7).encode(),
    );
    expect(edit.kind, WireKind.edit);
    expect(edit.id, 'm1');
    expect(edit.seq, 7);
    final del = WireEnvelope.decode(
      const WireEnvelope.del('m2', seq: 9).encode(),
    );
    expect(del.kind, WireKind.del);
    expect(del.seq, 9);
  });

  test('a sync beacon round-trips its body (and carries the v:2 marker)', () {
    final raw = const WireEnvelope.sync('{"hw":{"a":3}}').encode();
    final out = WireEnvelope.decode(raw);
    expect(out.kind, WireKind.sync);
    expect(out.body, '{"hw":{"a":3}}');
    // v:2 is present on the wire so an un-upgraded decoder drops it (RULE WC).
    expect((jsonDecode(utf8.decode(raw)) as Map)['v'], 2);
  });

  test('fileMeta round-trips the filePost seq + send-time (convergence)', () {
    final raw = fileMetaEnvelope(
      transferId: 't1',
      name: 'photo.bin',
      size: 5000,
      count: 1,
      seq: 7,
      sentAtMs: 1782490000000,
    ).encode();
    final f = parseFileMeta(WireEnvelope.decode(raw).body);
    expect(f.transferId, 't1');
    expect(f.name, 'photo.bin');
    expect(f.seq, 7);
    expect(f.sentAtMs, 1782490000000);
    // An older sender omits both → null (the receiver allocates seq / receive ts).
    final legacy = parseFileMeta(
      fileMetaEnvelope(transferId: 't2', name: 'x', size: 1, count: 1).body,
    );
    expect(legacy.seq, isNull);
    expect(legacy.sentAtMs, isNull);
  });

  test('fileQuery round-trips (probe body parses as a meta; carries v:2)', () {
    final raw = fileQueryEnvelope(
      transferId: 't9',
      name: 'doc.pdf',
      seq: 4,
      sentAtMs: 1782490000000,
    ).encode();
    final out = WireEnvelope.decode(raw);
    expect(out.kind, WireKind.fileQuery);
    final f = parseFileMeta(out.body); // a probe reuses the meta body shape
    expect(f.transferId, 't9');
    expect(f.name, 'doc.pdf');
    expect(f.seq, 4);
    expect(f.sentAtMs, 1782490000000);
    expect((jsonDecode(utf8.decode(raw)) as Map)['v'], 2);
  });

  test('a file chunk wire frame stays under the 6144 auth_deliver cap', () {
    // veil's anonymous authenticated send (the live path) drops any message
    // whose encoded size exceeds MAX_AUTH_DELIVER_MSG_BYTES = 6144 bytes — a
    // chunk is base64 + JSON-wrapped, so a too-large raw chunk silently kills
    // every file frame on the live path. The wire chunk size (4000) must encode
    // to comfortably under 6144 (leaving room for the AuthDeliver header/sig).
    const cap = 6144;
    final tid = 'a1b2c3d4-e5f6-7890-abcd-ef0123456789'; // realistic uuid length
    Uint8List frame(int raw) => fileChunkEnvelope(
      transferId: tid,
      index: 3,
      total: 99,
      data: Uint8List(raw),
    ).encode();
    expect(
      frame(4000).length,
      lessThan(cap - 400),
      reason:
          'the 4000-byte wire chunk must fit the auth_deliver cap '
          'with margin for the AuthDeliver framing',
    );
    // Document the regression: the old 6000-byte chunk overflowed the cap.
    expect(
      frame(6000).length,
      greaterThan(cap),
      reason:
          'the old 6000-byte chunk exceeded the cap — every file frame '
          'was dropped on the live path',
    );
  });

  test('fileNack round-trips missing indices; absent m means "all"', () {
    final some = parseFileNack(
      WireEnvelope.decode(
        fileNackEnvelope(transferId: 't9', missing: [1, 4, 7]).encode(),
      ).body,
    );
    expect(some.transferId, 't9');
    expect(some.missing, [1, 4, 7]);
    // null missing → "send me everything".
    final all = parseFileNack(
      WireEnvelope.decode(
        fileNackEnvelope(transferId: 't9', missing: null).encode(),
      ).body,
    );
    expect(all.missing, isNull);
  });

  // The wire carries `kind.index`, so the enum's ORDER is the protocol
  // (audit P3-26). These pin the whole layout, not one slot's neighbours:
  // renumbering is silent on both ends, so the only place it can be caught is
  // here.

  test('the wire layout matches the registry, kind for kind', () {
    // Deliberately compared as NAME LISTS: a diff then says which kind moved
    // and where to, instead of "expected 46, got 45".
    expect(
      WireKind.values.map((k) => k.name).toList(),
      kWireKindOrder,
      reason:
          'a kind was inserted, removed or reordered — every wire index after '
          'it now means something else to an older peer. Append before '
          '`unknown` and update kWireKindOrder in the same commit.',
    );
  });

  test('every registry entry lands on its own index', () {
    for (var i = 0; i < kWireKindOrder.length; i++) {
      expect(
        WireKind.values[i].name,
        kWireKindOrder[i],
        reason: 'wire index $i is not ${kWireKindOrder[i]}',
      );
    }
  });

  test('unknown stays last, so a newer kind decodes to it', () {
    // RULE WC: an out-of-range index from a newer build must fall through to
    // `unknown`. That only holds while `unknown` is the final variant.
    expect(WireKind.values.last, WireKind.unknown);
    expect(kWireKindOrder.last, 'unknown');
  });

  test('reserved slots are declared, with a reason', () {
    expect(kReservedWireKinds, isNotEmpty);
    for (final entry in kReservedWireKinds.entries) {
      expect(
        kWireKindOrder[entry.key.index],
        entry.key.name,
        reason: 'a reserved slot moved — that is the one thing it must not do',
      );
      expect(
        entry.value.length,
        greaterThan(20),
        reason:
            'a reserved slot without a real reason becomes a slot nobody dares '
            'touch and nobody remembers why',
      );
    }
  });

  test('a reserved kind is not reachable as a normal kind', () {
    // It must decode to ITSELF rather than to `unknown`, so an old
    // experimental frame is recognised and dropped instead of being read as
    // whatever kind would otherwise sit at that index.
    expect(kReservedWireKinds.containsKey(WireKind.fileStream), isTrue);
    expect(WireKind.fileStream.index, 13);
  });

  test('a frame on the reserved slot decodes to it, so it can be dropped', () {
    // What an experimental old sender would have put on the wire.
    final raw = WireEnvelope(
      WireKind.fileStream,
      jsonEncode({'tid': 'big-1', 'name': 'movie.mp4', 'size': 50000000}),
    ).encode();
    final out = WireEnvelope.decode(raw);
    expect(
      out.kind,
      WireKind.fileStream,
      reason: 'must be recognised as reserved, not mistaken for another kind',
    );
    expect(
      (jsonDecode(utf8.decode(raw)) as Map)['v'],
      2,
      reason: 'sits past `sync`, so it drops on un-upgraded builds (RULE WC)',
    );
  });

  test('a reconnect frame round-trips its greeting (+ v:2 marker)', () {
    final raw = const WireEnvelope.reconnect('we were connected').encode();
    final out = WireEnvelope.decode(raw);
    expect(out.kind, WireKind.reconnect);
    expect(out.body, 'we were connected');
    expect((jsonDecode(utf8.decode(raw)) as Map)['v'], 2);
  });

  test(
    'content-layer frames round-trip (manifest / pieceRequest / pieceChunk)',
    () {
      // contentManifest carries the manifest JSON verbatim.
      final cm = WireEnvelope.decode(
        contentManifestEnvelope('{"id":"abc","name":"x"}').encode(),
      );
      expect(cm.kind, WireKind.contentManifest);
      expect(cm.body, '{"id":"abc","name":"x"}');

      // pieceRequest: specific indices, and "all" (absent).
      final some = parsePieceRequest(
        WireEnvelope.decode(
          pieceRequestEnvelope(contentId: 'c1', indices: [2, 5]).encode(),
        ).body,
      );
      expect(some.contentId, 'c1');
      expect(some.indices, [2, 5]);
      final all = parsePieceRequest(
        WireEnvelope.decode(
          pieceRequestEnvelope(contentId: 'c1', indices: null).encode(),
        ).body,
      );
      expect(all.indices, isNull);
      expect(all.bitmaps, isNull);

      // chunk-granular: per-piece missing-chunk bitmaps round-trip.
      final bmReq = parsePieceRequest(
        WireEnvelope.decode(
          pieceRequestEnvelope(
            contentId: 'c1',
            bitmaps: {
              2: Uint8List.fromList([0x05]),
              7: Uint8List.fromList([0xff, 0x01]),
            },
          ).encode(),
        ).body,
      );
      expect(bmReq.contentId, 'c1');
      expect(bmReq.bitmaps!.keys.toSet(), {2, 7});
      expect(bmReq.bitmaps![2], [0x05]);
      expect(bmReq.bitmaps![7], [0xff, 0x01]);

      // pieceChunk: (piece, chunk) coordinates + data.
      final pc = parsePieceChunk(
        WireEnvelope.decode(
          pieceChunkEnvelope(
            contentId: 'c1',
            pieceIndex: 3,
            chunkIndex: 7,
            chunkCount: 64,
            data: Uint8List.fromList([1, 2, 3, 4]),
          ).encode(),
        ).body,
      );
      expect(pc.contentId, 'c1');
      expect(pc.pieceIndex, 3);
      expect(pc.chunkIndex, 7);
      expect(pc.chunkCount, 64);
      expect(pc.data, [1, 2, 3, 4]);
      // All three carry v:2 → un-upgraded builds drop them (RULE WC).
      for (final e in [
        contentManifestEnvelope('{}'),
        pieceRequestEnvelope(contentId: 'c', indices: null),
        pieceChunkEnvelope(
          contentId: 'c',
          pieceIndex: 0,
          chunkIndex: 0,
          chunkCount: 1,
          data: Uint8List(1),
        ),
      ]) {
        expect((jsonDecode(utf8.decode(e.encode())) as Map)['v'], 2);
      }
    },
  );

  test('a voidSeq frame round-trips its seq with no id/body', () {
    final out = WireEnvelope.decode(const WireEnvelope.voidSeq(5).encode());
    expect(out.kind, WireKind.voidSeq);
    expect(out.seq, 5);
    expect(out.id, isNull);
    expect(out.body, isEmpty);
  });

  test('RULE WC: a structured v:2 frame whose kind this build does not know '
      'decodes to the DROP sentinel — never rendered as chat text', () {
    // A future build's kind (out of this build's range) carried as a v:2 frame.
    final future = Uint8List.fromList(
      utf8.encode('{"t":99,"b":"{\\"hw\\":{}}","v":2}'),
    );
    final out = WireEnvelope.decode(future);
    expect(
      out.kind,
      WireKind.unknown,
      reason: 'a v:2 frame from a newer build must be dropped, not shown',
    );
    expect(out.kind, isNot(WireKind.message));
  });

  test('a NON-v2 out-of-range frame still falls back to a plain message '
      '(legacy compatibility unchanged)', () {
    final legacy = Uint8List.fromList(utf8.encode('{"t":99,"b":"hi"}'));
    expect(WireEnvelope.decode(legacy).kind, WireKind.message);
  });

  test('the unknown sentinel index is never decoded to a real kind', () {
    // Even WITHOUT a v marker, the unknown sentinel's own index must not map to
    // a usable kind — it falls back to a plain message (it is decode-only).
    final raw = Uint8List.fromList(
      utf8.encode('{"t":${WireKind.unknown.index},"b":"x"}'),
    );
    expect(WireEnvelope.decode(raw).kind, WireKind.message);
  });

  test('reaction round-trips: target id in `i`, emoji in `b`, v:2', () {
    final raw = const WireEnvelope.reaction('msg-1', '👍').encode();
    final out = WireEnvelope.decode(raw);
    expect(out.kind, WireKind.reaction);
    expect(out.id, 'msg-1');
    expect(out.body, '👍');
    // v:2 so a build predating reactions drops it, never shows it as chat.
    expect((jsonDecode(utf8.decode(raw)) as Map)['v'], 2);
  });

  test('an empty-body reaction (removal) round-trips', () {
    final out = WireEnvelope.decode(
      const WireEnvelope.reaction('m', '').encode(),
    );
    expect(out.kind, WireKind.reaction);
    expect(out.id, 'm');
    expect(out.body, '');
  });

  test('group chunk transfer ACK opt-in preserves the legacy default', () {
    for (final transferAck in [false, true]) {
      final envelope = groupEntryChunkEnvelope(
        transferId: 'fixture',
        index: 0,
        count: 2,
        data: Uint8List.fromList([1, 2]),
        transferAck: transferAck,
      );
      final part = parseGroupEntryChunk(envelope.body);
      expect(part.transferAck, transferAck);
      expect(part.data, [1, 2]);
      expect((jsonDecode(envelope.body) as Map).containsKey('a'), transferAck);
    }
  });

  test('unknown group chunk ACK mode fails closed', () {
    for (final mode in [false, true, 0, 2, '1', null]) {
      final body = jsonEncode({
        'tid': 'fixture',
        'i': 0,
        'n': 1,
        'd': 'AQ==',
        'a': mode,
      });
      expect(() => parseGroupEntryChunk(body), throwsFormatException);
    }
  });

  test('groupEntryChunk round-trips (tid/index/count/data) as v:2', () {
    final data = Uint8List.fromList(List.generate(300, (i) => i & 0xff));
    final raw = groupEntryChunkEnvelope(
      transferId: 'grp:abcd:42',
      index: 2,
      count: 5,
      data: data,
    ).encode();
    final env = WireEnvelope.decode(raw);
    expect(env.kind, WireKind.groupEntryChunk);
    final f = parseGroupEntryChunk(env.body);
    expect(f.transferId, 'grp:abcd:42');
    expect(f.index, 2);
    expect(f.count, 5);
    expect(f.data, data);
    // v:2 so an older decoder drops it (RULE WC) instead of showing it as chat.
    expect((jsonDecode(utf8.decode(raw)) as Map)['v'], 2);
  });

  test('splitting a bundle into groupEntryChunks reassembles byte-exact', () {
    // Mirrors the send/receive split: chunk the UTF-8 bytes, base64 each into a
    // frame, then concatenate the parsed chunks back in index order.
    final bundle = jsonEncode({
      'm': {'name': 'Pics'},
      'g': [
        {'body': 'x' * 9000}, // forces several chunks
      ],
    });
    final bytes = Uint8List.fromList(utf8.encode(bundle));
    const chunk = 4000;
    final count = (bytes.length + chunk - 1) ~/ chunk;
    expect(count, greaterThan(1), reason: 'must actually split');
    final frames = <Uint8List>[];
    for (var i = 0; i < count; i++) {
      final start = i * chunk;
      final end = start + chunk < bytes.length ? start + chunk : bytes.length;
      frames.add(
        groupEntryChunkEnvelope(
          transferId: 'grp:z:1',
          index: i,
          count: count,
          data: Uint8List.sublistView(bytes, start, end),
        ).encode(),
      );
    }
    // EVERY chunk frame stays under the auth_deliver 6144 cap (the whole point).
    for (final fr in frames) {
      expect(fr.length, lessThanOrEqualTo(6144));
    }
    final parts = <int, Uint8List>{};
    for (final fr in frames) {
      final f = parseGroupEntryChunk(WireEnvelope.decode(fr).body);
      parts[f.index] = f.data;
    }
    final joined = <int>[];
    for (var i = 0; i < count; i++) {
      joined.addAll(parts[i]!);
    }
    expect(utf8.decode(joined), bundle);
  });

  test('groupContentRequest round-trips as v:2 (RULE WC drop on old builds)', () {
    const env = WireEnvelope.groupContentRequest('{"gid":"aa","cid":"bb"}');
    final bytes = env.encode();
    // Carries the structural v:2 marker so a pre-content-path decoder DROPS it.
    expect(jsonDecode(utf8.decode(bytes))['v'], 2);
    final rt = WireEnvelope.decode(bytes);
    expect(rt.kind, WireKind.groupContentRequest);
    expect(rt.body, '{"gid":"aa","cid":"bb"}');
  });

  test('groupContentReceipt is a distinct v:2 live-only frame', () {
    expect(
      WireKind.spaceModerationAppealDecision.index,
      38,
      reason: 'new wire kinds are append-only; existing indices cannot shift',
    );
    expect(WireKind.groupContentReceipt.index, 39);
    const env = WireEnvelope.groupContentReceipt(
      '{"gid":"aa","cid":"bb","n":"cc"}',
    );
    final bytes = env.encode();
    expect(jsonDecode(utf8.decode(bytes))['v'], 2);
    final roundTrip = WireEnvelope.decode(bytes);
    expect(roundTrip.kind, WireKind.groupContentReceipt);
    expect(roundTrip.body, '{"gid":"aa","cid":"bb","n":"cc"}');
  });

  test('groupContentManifest is a distinct v:2 scoped holder frame', () {
    expect(
      WireKind.groupContentReceipt.index,
      39,
      reason: 'new wire kinds are append-only; existing indices cannot shift',
    );
    expect(WireKind.groupContentManifest.index, 40);
    final bytes = groupContentManifestEnvelope(
      '{"id":"abc","name":"x"}',
    ).encode();
    expect(jsonDecode(utf8.decode(bytes))['v'], 2);
    final roundTrip = WireEnvelope.decode(bytes);
    expect(roundTrip.kind, WireKind.groupContentManifest);
    expect(roundTrip.body, '{"id":"abc","name":"x"}');
  });

  test('public feed/media frames are append-only live-only v:2 frames', () {
    expect(
      WireKind.groupContentManifest.index,
      40,
      reason: 'existing wire indices cannot shift',
    );
    expect(WireKind.spacePublicFeedRequest.index, 41);
    expect(WireKind.spacePublicFeedChunk.index, 42);
    expect(WireKind.spacePublicMediaGrantRequest.index, 43);

    for (final env in const [
      WireEnvelope.spacePublicFeedRequest('{"nonce":"aa"}'),
      WireEnvelope.spacePublicFeedChunk('{"nonce":"aa","index":0}'),
      WireEnvelope.spacePublicMediaGrantRequest('{"nonce":"aa","cid":"bb"}'),
    ]) {
      final bytes = env.encode();
      expect(jsonDecode(utf8.decode(bytes))['v'], 2);
      final roundTrip = WireEnvelope.decode(bytes);
      expect(roundTrip.kind, env.kind);
      expect(roundTrip.body, env.body);
      expect(roundTrip.frameId, isNull);
    }
  });
}
