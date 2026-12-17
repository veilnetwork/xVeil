// Mint content-request canonical bytes with the SHIPPED Dart codec.
//
// The browser's content_request builds these bytes from a reading of
// GroupContentRequest.canonicalBytes (group_content.dart:118-130). Reading is not
// checking: this emits the real producer's bytes so the browser's output can be
// compared byte for byte, the same way the admission verifier was checked against the
// native certificate encoder.
//
// Run: dart run browser/tool/mint_content_request.dart
// Prints one JSON object per case.
//
// ignore_for_file: avoid_relative_lib_imports
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../lib/core/ids.dart';
import '../../lib/domain/group_content.dart';

NodeId id(int byte) => NodeId.fromHex(
  List.filled(32, byte).map((v) => v.toRadixString(16).padLeft(2, '0')).join(),
);

void main() {
  final gid = id(2);
  // BLAKE3 of the fixed test key [7u8;32], from cargo run --example node_id_hex.
  // The browser refuses a requester that is not BLAKE3(pk), so a synthetic id would
  // make the comparison impossible rather than merely different.
  final requester = NodeId.fromHex(
    'ebaf85b465a09de21b398fb112c1500f2cbe658c42f379e0c0f18d24b819f637',
  );
  final channel = id(4);
  const cid = '0303030303030303030303030303030303030303030303030303030303030303';
  const nonce = '0a0a0a0a0a0a0a0a0a0a0a0a';
  const ts = 5;

  for (final scoped in [false, true]) {
    final req = GroupContentRequest(
      groupId: gid,
      contentId: cid,
      requester: requester,
      nonce: nonce,
      tsMs: ts,
      channelId: scoped ? channel : null,
      channelEpoch: scoped ? 2 : null,
      signature: Uint8List(0),
    );
    stdout.writeln(
      jsonEncode({
        'name': scoped ? 'scoped' : 'plain',
        'gid': gid.hex,
        'cid': cid,
        'requester': requester.hex,
        'nonce': nonce,
        'ts': ts,
        'channelId': scoped ? channel.hex : null,
        'channelEpoch': scoped ? 2 : null,
        'canonical': base64.encode(req.canonicalBytes()),
      }),
    );
  }
}