import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../core/ids.dart';
import '../crypto/blake3.dart';
import '../data/transport/bootstrap_invite.dart';
import '../data/transport/device_link_invite.dart';

/// Do two identifiers name THE SAME DEVICE?
///
/// Asked at both points of the device-link ceremony -- the invite check and the
/// adoption guard -- and answered here so the two cannot drift.
///
/// The identifiers are DEVICE node ids: the hash of a device's own transport
/// key, which differs between two devices of one identity where the identity
/// address cannot. Comparing identity addresses is what made a sibling read as
/// self, refusing linking first as "self device" and then as "admission
/// rejected".
///
/// A null on either side means the other end is on a build that did not carry
/// its device id. The fallback compares what is there, which for two devices of
/// one identity means "self" and a refusal: conservative on purpose, since the
/// alternative is admitting a device on an identifier that cannot tell it from
/// this one.
bool isSameDevice({
  required NodeId? theirDevice,
  required NodeId? myDevice,
  required NodeId theirIdentity,
  required NodeId myIdentity,
}) => (theirDevice != null && myDevice != null)
    ? theirDevice == myDevice
    : theirIdentity == myIdentity;

NodeId? _optionalNodeId(String? hex) =>
    (hex == null || hex.isEmpty) ? null : NodeId.fromHex(hex);

final class OnlineDeviceLinkOffer {
  OnlineDeviceLinkOffer._(this.sourcePublicKey, this.recipient, this.nonce);

  final Uint8List sourcePublicKey;
  final NodeId recipient;
  final String nonce;

  static OnlineDeviceLinkOffer create(
    Uint8List sourcePublicKey,
    NodeId recipient,
  ) {
    final random = Random.secure();
    final nonce = hexOfBytes(
      Uint8List.fromList(List.generate(32, (_) => random.nextInt(256))),
    );
    return _validated(sourcePublicKey, recipient, nonce);
  }

  static OnlineDeviceLinkOffer parse(
    Object? key,
    Object? recipient,
    Object? nonce,
  ) {
    if (key is! String ||
        key.length != 64 ||
        recipient is! String ||
        recipient.length != 64 ||
        nonce is! String) {
      throw const FormatException('invalid online pairing offer');
    }
    return _validated(
      NodeId.fromHex(key).bytes,
      NodeId.fromHex(recipient),
      nonce,
    );
  }

  static OnlineDeviceLinkOffer _validated(
    Uint8List key,
    NodeId recipient,
    String nonce,
  ) {
    if (key.length != 32 || !RegExp(r'^[0-9a-f]{64}$').hasMatch(nonce)) {
      throw const FormatException('invalid online pairing offer');
    }
    return OnlineDeviceLinkOffer._(Uint8List.fromList(key), recipient, nonce);
  }

  NodeId get sourceDevice => NodeId(blake3Hash(sourcePublicKey));

  Map<String, String> toParams() => {
    'pk': hexOfBytes(sourcePublicKey),
    'to': recipient.hex,
    'n': nonce,
  };
}

/// Short, public QR token that authorizes one explicit device-group adoption.
/// The encrypted sovereign bundle itself is NOT in the QR: it travels in the
/// durable group snapshot and is pinned by [manifestHash].
class DeviceLinkToken {
  DeviceLinkToken({
    required this.groupId,
    required this.source,
    required this.manifestHash,
    required this.sourceInvite,
    required this.expiresAtMs,
    this.sourceDevice,
    this.document,
    this.onlineOffer,
  });

  final NodeId groupId;
  final NodeId source;
  final Uint8List manifestHash;
  final BootstrapInvite sourceInvite;
  final int expiresAtMs;

  /// Which DEVICE of the source identity issued this -- its own transport node
  /// id. Null from a build that predates the field; [isSameDevice] falls back
  /// to identity ids then.
  final NodeId? sourceDevice;

  /// The source's signed identity document, by then naming BOTH devices.
  ///
  /// The counterpart to the document the device-link invite carries, and the
  /// half that was missing. The invite moves the target's document to the
  /// source, so the source learns the device it is about to admit; nothing
  /// moved the other way, so the target finished the ceremony still holding a
  /// document that named only itself. A device that does not know its sibling
  /// publishes a registry of one and can seal nothing to it — the link worked
  /// in one direction and looked complete.
  ///
  /// Carried HERE for the same reason: the ceremony is the one out-of-band
  /// channel a person operates by hand, at the one moment both devices are
  /// trusted, and it is the only way out of the deadlock where the merge that
  /// would let the two reach each other is itself a message between them.
  final Uint8List? document;
  final OnlineDeviceLinkOffer? onlineOffer;

  static const _scheme = 'veil';
  static const _path = 'xveil-device';

  /// The membership half's own budget PLUS the document's, added up rather than
  /// one governing the other.
  ///
  /// 8 KiB used to cover the whole string, document included, and that made the
  /// envelope smaller than a document the node accepts: measured against a
  /// `tcp://` source invite the largest document a token could carry was 5 793
  /// bytes, so an identity with enough revocations behind it could no longer
  /// issue an adoption token — `FormatException: device-link token too large`,
  /// and no new device could ever be linked again. The 8 KiB stays as what it
  /// really was, the ceiling on everything that is NOT the document: ids, the
  /// expiry, and the percent-encoded source invite, measured at 462 chars for
  /// all of it together.
  static const _maxChars = 8 * 1024 + kMaxEncodedDocumentChars;

  bool isExpired(int nowMs) => expiresAtMs <= nowMs;

  String toUri() => Uri(
    scheme: _scheme,
    path: _path,
    queryParameters: {
      'v': onlineOffer == null ? '1' : '2',
      'gid': groupId.hex,
      'src': source.hex,
      'mh': base64Url.encode(manifestHash).replaceAll('=', ''),
      'exp': '$expiresAtMs',
      'invite': sourceInvite.toUri(),
      'sd': ?sourceDevice?.hex,
      'doc': ?_encodedDocument,
      ...?onlineOffer?.toParams(),
    },
  ).toString();

  /// Shared with the device-link invite, deliberately: both travel inside
  /// strings split on '&' and '=', both are bounded by what the node accepts,
  /// and two copies of that arithmetic is two places for the envelope to end up
  /// smaller than the document again.
  String? get _encodedDocument => encodedLinkDocument(document);

  Map<String, dynamic> toJson() => {
    'v': onlineOffer == null ? 1 : 2,
    'gid': groupId.hex,
    'src': source.hex,
    'mh': base64.encode(manifestHash),
    'exp': expiresAtMs,
    'invite': sourceInvite.toUri(),
    'sd': ?sourceDevice?.hex,
    'doc': ?_encodedDocument,
    ...?onlineOffer?.toParams(),
  };

  static DeviceLinkToken? fromJson(Object? value) {
    if (value is! Map) return null;
    try {
      final version = value['v'];
      if ((version != 1 && version != 2) ||
          (version == 1 && ['pk', 'to', 'n'].any(value.containsKey)) ||
          value['gid'] is! String ||
          value['src'] is! String ||
          value['mh'] is! String ||
          value['exp'] is! int ||
          value['invite'] is! String) {
        return null;
      }
      return _validated(
        groupId: NodeId.fromHex(value['gid'] as String),
        source: NodeId.fromHex(value['src'] as String),
        manifestHash: Uint8List.fromList(base64.decode(value['mh'] as String)),
        sourceInvite: BootstrapInvite.parse(value['invite'] as String),
        expiresAtMs: value['exp'] as int,
        sourceDevice: value['sd'] is String
            ? NodeId.fromHex(value['sd'] as String)
            : null,
        document: decodedLinkDocument(value['doc']),
        onlineOffer: version == 2
            ? OnlineDeviceLinkOffer.parse(value['pk'], value['to'], value['n'])
            : null,
      );
    } catch (_) {
      return null;
    }
  }

  static DeviceLinkToken parse(String raw) {
    final text = raw.trim();
    if (text.length > _maxChars) {
      throw const FormatException('device-link token too large');
    }
    final uri = Uri.parse(text);
    final version = uri.queryParameters['v'];
    if (uri.scheme != _scheme ||
        uri.path != _path ||
        (version != '1' && version != '2') ||
        (version == '1' &&
            ['pk', 'to', 'n'].any(uri.queryParameters.containsKey))) {
      throw const FormatException('not an xVeil device-link token');
    }
    try {
      final gid = uri.queryParameters['gid'];
      final src = uri.queryParameters['src'];
      final mh = uri.queryParameters['mh'];
      final exp = int.tryParse(uri.queryParameters['exp'] ?? '');
      final invite = uri.queryParameters['invite'];
      if (gid == null ||
          src == null ||
          mh == null ||
          exp == null ||
          invite == null) {
        throw const FormatException('device-link token missing fields');
      }
      final padded = mh.padRight((mh.length + 3) ~/ 4 * 4, '=');
      return _validated(
        groupId: NodeId.fromHex(gid),
        source: NodeId.fromHex(src),
        manifestHash: Uint8List.fromList(base64Url.decode(padded)),
        sourceInvite: BootstrapInvite.parse(invite),
        expiresAtMs: exp,
        sourceDevice: _optionalNodeId(uri.queryParameters['sd']),
        document: decodedLinkDocument(uri.queryParameters['doc']),
        onlineOffer: version == '2'
            ? OnlineDeviceLinkOffer.parse(
                uri.queryParameters['pk'],
                uri.queryParameters['to'],
                uri.queryParameters['n'],
              )
            : null,
      );
    } catch (e) {
      if (e is FormatException) rethrow;
      throw const FormatException('invalid xVeil device-link token');
    }
  }

  static DeviceLinkToken _validated({
    required NodeId groupId,
    required NodeId source,
    required Uint8List manifestHash,
    required BootstrapInvite sourceInvite,
    required int expiresAtMs,
    NodeId? sourceDevice,
    Uint8List? document,
    OnlineDeviceLinkOffer? onlineOffer,
  }) {
    if (manifestHash.length != 32 ||
        sourceInvite.nodeId != source ||
        expiresAtMs <= 0 ||
        (onlineOffer != null && onlineOffer.sourceDevice != sourceDevice)) {
      throw const FormatException('invalid xVeil device-link binding');
    }
    return DeviceLinkToken(
      groupId: groupId,
      source: source,
      manifestHash: manifestHash,
      sourceInvite: sourceInvite,
      expiresAtMs: expiresAtMs,
      sourceDevice: sourceDevice,
      document: document,
      onlineOffer: onlineOffer,
    );
  }
}

/// Whether a device that has just accepted [token] must restart its node to
/// become what it agreed to be.
///
/// A device joining an identity boots under a throwaway one of its own, and
/// the running node cannot swap identities in place: re-reading the merged
/// document is refused when the identity changes, so the node went on
/// answering, publishing and decrypting as the throwaway. The source sealed
/// for the identity it had just admitted, and the new device dropped every
/// frame (111 on the stand) until someone happened to restart the app —
/// linking only ever worked on the stand because devices were restarted
/// by hand.
bool adoptionNeedsNodeRestart({
  required NodeId runningIdentity,
  required DeviceLinkToken token,
}) => runningIdentity != token.source;
