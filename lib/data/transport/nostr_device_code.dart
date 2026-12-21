import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../../core/ids.dart';
import '../../crypto/blake3.dart';

/// Private pairing code for address offers only. The relay sees a derived
/// label, never the code. A decrypted offer still needs a device signature
/// verified against the current local identity document.
final class NostrDeviceCode {
  NostrDeviceCode._(this.incoming, this.outgoing, this._key);

  final Uint8List incoming;
  final Uint8List outgoing;
  final SecretKey _key;
  static final _cipher = Chacha20.poly1305Aead();

  static String create(NodeId identity, NodeId local, NodeId remote) {
    if (identity == local || identity == remote || local == remote) {
      throw const FormatException();
    }
    final random = Random.secure();
    final secret = base64Url.encode(
      List.generate(32, (_) => random.nextInt(256)),
    );
    return 'xvd1.${identity.hex}.${local.hex}.${remote.hex}.$secret';
  }

  static NostrDeviceCode parse(
    String code,
    NodeId identity,
    NodeId local,
    NodeId remote,
  ) {
    final fields = code.split('.');
    if (fields.length != 5 ||
        fields.first != 'xvd1' ||
        fields[1] != identity.hex ||
        local == remote ||
        local == identity ||
        remote == identity ||
        !((fields[2] == local.hex && fields[3] == remote.hex) ||
            (fields[2] == remote.hex && fields[3] == local.hex)) ||
        fields.last.length != 44) {
      throw const FormatException();
    }
    final bytes = base64Url.decode(fields.last);
    if (bytes.length != 32 || base64Url.encode(bytes) != fields.last) {
      throw const FormatException();
    }
    Uint8List label(NodeId sender, NodeId recipient) => blake3DeriveKey(
      'xveil.nostr.device.label.v1',
      Uint8List.fromList([
        ...identity.bytes,
        ...sender.bytes,
        ...recipient.bytes,
        ...bytes,
      ]),
    );
    return NostrDeviceCode._(
      label(remote, local),
      label(local, remote),
      SecretKey(blake3DeriveKey('xveil.nostr.device.key.v1', bytes)),
    );
  }

  Future<Uint8List> seal(Uint8List data) async {
    final box = await _cipher.encrypt(data, secretKey: _key, aad: outgoing);
    return Uint8List.fromList(box.concatenation());
  }

  Future<Uint8List> open(Uint8List data) async {
    final box = SecretBox.fromConcatenation(
      data,
      nonceLength: _cipher.nonceLength,
      macLength: _cipher.macAlgorithm.macLength,
    );
    return Uint8List.fromList(
      await _cipher.decrypt(box, secretKey: _key, aad: incoming),
    );
  }
}
