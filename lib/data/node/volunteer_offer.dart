import 'dart:convert';
import 'dart:ffi';

import '../transport/bootstrap_invite.dart';
import 'embedded_node.dart';
import 'network_flavor.dart';

/// The temporary node signs its own endpoint. The enclosing mailbox envelope
/// separately authenticates the contact who sent it.
final class VolunteerOffer {
  VolunteerOffer._(this.uri, this.issued, this.expires, this.wire);
  final String uri;
  final int issued;
  final int expires;
  final String wire;
  static int get _now => DateTime.now().millisecondsSinceEpoch ~/ 1000;
  bool get current => validAt(_now);
  bool validAt(int now) =>
      issued >= 0 && issued <= now && now < expires && expires - issued <= 900;

  static List<Object> _fields(String uri, int start, int end) => [
    'xveil.volunteer.v1',
    veilNetwork.name,
    start,
    end,
    uri,
  ];

  static VolunteerOffer issue(
    String identity,
    BootstrapInvite invite,
    Duration remaining,
    DynamicLibrary lib,
  ) {
    final start = _now;
    final end =
        start + RangeError.checkValueInInterval(remaining.inSeconds, 1, 900);
    final fields = _fields(invite.toUri(), start, end);
    final signed = EmbeddedNode.signMessage(
      identity,
      utf8.encode(jsonEncode(fields)),
      lib: lib,
    );
    final wire = jsonEncode([...fields, base64.encode(signed.signature)]);
    return verify(wire, lib: lib) ??
        (throw StateError('Invalid volunteer signature'));
  }

  static VolunteerOffer? verify(String wire, {DynamicLibrary? lib}) {
    if (wire.length > 2048) return null;
    try {
      final row = jsonDecode(wire);
      if (row case [_, _, int start, int end, String uri, String signature]) {
        final offer = VolunteerOffer._(uri, start, end, wire);
        if (!offer.current || signature.length != 88) return null;
        final fields = _fields(uri, start, end);
        final bytes = base64.decode(signature);
        if (jsonEncode([...fields, base64.encode(bytes)]) != wire) return null;
        final invite = BootstrapInvite.parse(uri);
        if (invite.toUri() != uri ||
            invite.algo != 'ed25519' ||
            invite.nonce.length != 4 ||
            !EmbeddedNode.verifyMessage(
              nodeId: invite.nodeId.bytes,
              publicKey: invite.publicKey,
              message: utf8.encode(jsonEncode(fields)),
              signature: bytes,
              lib: lib,
            )) {
          return null;
        }
        return offer;
      }
    } catch (_) {
      // Ignore malformed remote input and unavailable native verification.
    }
    return null;
  }
}
