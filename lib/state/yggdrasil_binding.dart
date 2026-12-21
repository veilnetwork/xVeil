import 'dart:convert';
import 'dart:typed_data';

import '../core/ids.dart';
import '../crypto/blake3.dart';
import '../data/node/yggdrasil.dart';
import '../data/transport/bootstrap_invite.dart';
import 'group_crypto.dart';
import 'group_service.dart';

/// The device signs for its identity. The receiver already knows the identity
/// document and never imports a delegation from the endpoint announcement.
class YggdrasilBinding {
  YggdrasilBinding(this.signer);
  final NativeGroupSigner signer;

  static bool isAddress(String uri) {
    try {
      return isYggdrasilTransport(BootstrapInvite.parse(uri).transport ?? '');
    } catch (_) {
      return false;
    }
  }

  static Uint8List _bytes(
    String owner,
    String target,
    String device,
    int issued,
    List<String> offers,
    bool request,
  ) => utf8.encode(
    jsonEncode([
      'xveil/yggdrasil/offer/v1',
      owner,
      target,
      device,
      issued,
      offers,
      request,
    ]),
  );

  Map<String, String> sign(
    NodeId target,
    String device,
    int issued,
    List<String> offers,
    bool request,
  ) {
    final owner = signer.selfId.hex;
    final result = signer.signDetached(
      _bytes(owner, target.hex, device, issued, offers, request),
    );
    if (NodeId(blake3Hash(result.publicKey)).hex != device) {
      throw StateError('Yggdrasil signing device changed');
    }
    return {
      'owner': owner,
      'to': target.hex,
      'key': base64Encode(result.publicKey),
      'sig': base64Encode(result.signature),
    };
  }

  bool accepts(
    Object? proof,
    NodeId author,
    NodeId localDevice,
    String device,
    int issued,
    List<String> offers,
    bool request,
    DateTime now,
  ) {
    try {
      final age = now.millisecondsSinceEpoch - issued;
      if (issued <= 0 ||
          age < -30000 ||
          age > 120000 ||
          proof is! Map ||
          proof['owner'] != author.hex) {
        return false;
      }
      final target = proof['to'] as String;
      if (target != signer.selfId.hex && target != localDevice.hex) {
        return false;
      }
      final key = proof['key'] as String;
      final signature = proof['sig'] as String;
      if (key.length != 44 || signature.length != 88) return false;
      final pk = base64Decode(key);
      if (pk.length != 32 || NodeId(blake3Hash(pk)).hex != device) return false;
      for (final uri in offers) {
        final invite = BootstrapInvite.parse(uri);
        if (isYggdrasilTransport(invite.transport ?? '') &&
            (!isCanonicalYggdrasilEndpoint(invite.transport!) ||
                invite.toUri() != uri ||
                invite.nodeId.hex != device)) {
          return false;
        }
      }
      return verifyLiveDeviceSignature(
        author: author,
        publicKey: pk,
        message: _bytes(author.hex, target, device, issued, offers, request),
        signature: base64Decode(signature),
        publicationTime: signer.publicationTime,
        lib: signer.lib,
      );
    } catch (_) {
      return false;
    }
  }
}
