// ignore_for_file: avoid_relative_lib_imports
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../lib/core/ids.dart';
import '../../lib/domain/group.dart';
import '../../lib/domain/group_policy.dart';

@JS('xveilDeviceRoster')
external set _roster(JSFunction fn);

@JS('xveilVerifyDeviceAuthority')
external JSBoolean verify(
  JSString algo,
  JSUint8Array owner,
  JSUint8Array pk,
  JSUint8Array message,
  JSUint8Array signature,
);

void registerDeviceRoster() {
  _roster = _verify.toJS;
}

// A fresh check of the signed identity document is also required by the
// transport. This verifies the independent group authority and its log.
JSString _verify(JSString json, JSUint8Array anchor, JSUint8Array device) {
  try {
    final pin = anchor.toDart;
    if (pin.length != 96 || json.toDart.length > 1024 * 1024) return ''.toJS;
    final bundle = jsonDecode(json.toDart) as Map;
    final m = SpaceManifest.fromJson(bundle['m']);
    final rows = bundle['c'] as List;
    if (m == null ||
        !m.isSovereignDevice ||
        m.version != SpaceManifest.sovereignDeviceVersion ||
        m.name != ' xveil.devices' ||
        m.groupId.hex != hexOfBytes(pin.sublist(0, 32)) ||
        (m.signatureAlgorithm != 'ed25519' && m.sovereignBundleHash == null) ||
        rows.isEmpty ||
        rows.length > 256) {
      return ''.toJS;
    }
    final digest = sha256.convert(utf8.encode(jsonEncode(m.toJson())));
    if (digest.toString() != hexOfBytes(pin.sublist(32, 64))) return ''.toJS;
    bool signed(Uint8List data, Uint8List signature) => verify(
      m.signatureAlgorithm!.toJS,
      m.owner.bytes.toJS,
      m.genesisPubKey.toJS,
      data.toJS,
      signature.toJS,
    ).toDart;
    if (!signed(m.canonicalBytes(), m.signature)) return ''.toJS;
    final entries = rows.map((row) => ControlEntry.fromJson(row)!).toList();
    final result = foldControlLog(
      owner: m.owner,
      entries: entries,
      initialName: m.name,
      verify: (e) =>
          e.isStructurallyValid &&
          e.groupId == m.groupId &&
          e.author == m.owner &&
          e.target != null &&
          e.retiredPreferenceHashes == null &&
          (e.op == ControlOp.addMember && e.role == GroupRole.member ||
              e.op == ControlOp.removeMember && e.role == null) &&
          hexOfBytes(e.authorPubKey) == hexOfBytes(m.genesisPubKey) &&
          signed(e.canonicalBytes(), e.signature),
    );
    if (result.rejected.isNotEmpty ||
        result.accepted.length != entries.length) {
      return ''.toJS;
    }
    final me = NodeId(device.toDart);
    if (me == m.owner || !result.state.isMember(me)) return ''.toJS;
    return jsonEncode({
      'members': result.state.members.keys.toList(),
      'chain': entries.map(controlEntryHash).toList(),
    }).toJS;
  } catch (_) {
    return ''.toJS;
  }
}
