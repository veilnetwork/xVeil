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
  // BLAKE3 of the ed25519 PUBLIC key for seed [7u8;32], from cargo run --example
  // node_id_hex. Hashing the seed instead would only match while the key was opaque.
  // The browser refuses a requester that is not BLAKE3(pk), so a synthetic id would
  // make the comparison impossible rather than merely different.
  final requester = NodeId.fromHex(
    '0871f3aabc26e4582c508af5c03884e6a96f0989d1dd8cfb49cd17ed25792433',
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