import 'dart:convert';
import 'dart:js_interop';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

// ignore: avoid_relative_lib_imports
import '../../lib/domain/group_message.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/group_payload.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/group_epoch.dart';

// The host Flutter app imports native plugins. Compile its pure domain
// sources directly into this standalone worker without linking those plugins.
// ignore: avoid_relative_lib_imports
import '../../lib/domain/group.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/group_policy.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/space_channel.dart';

@JS('xveilFold')
external set fold(JSFunction value);

@JS('xveilVerifyEntry')
external JSBoolean verify(
  JSUint8Array pk,
  JSUint8Array bytes,
  JSUint8Array sig,
);

GroupState? verified(Map bundle) {
  final manifest = SpaceManifest.fromJson(bundle['m']);
  final rows = bundle['c'] as List;
  if (manifest == null || !manifest.isSpace || rows.length > 64) {
    return null;
  }
  final entries = rows.map((entry) => ControlEntry.fromJson(entry)!).toList();
  final result = foldControlLog(
    owner: manifest.owner,
    entries: entries,
    initialName: manifest.name,
    initialDescription: manifest.description ?? '',
    verify: (entry) =>
        entry.author == manifest.owner &&
        entry.groupId == manifest.groupId &&
        entry.isStructurallyValid &&
        verify(
          entry.authorPubKey.toJS,
          entry.canonicalBytes().toJS,
          entry.signature.toJS,
        ).toDart,
  );
  if (result.rejected.isNotEmpty || result.accepted.length != entries.length) {
    return null;
  }
  return result.state;
}

JSString evaluate(JSString data) {
  try {
    final state = verified(jsonDecode(data.toDart) as Map);
    if (state == null) return ''.toJS;
    return jsonEncode([
      for (final channel in state.channels.values)
        if (!channel.archived && channel.access == SpaceChannelAccess.space)
          channel.name,
    ]).toJS;
  } catch (_) {
    return ''.toJS;
  }
}

@JS('xveilRead')
external set read(JSFunction value);

// Keep the preview to owner messages in an uninterrupted journal. Do not
// interpret lifecycle changes, deletions, ACLs or protected channel epochs
// as ordinary messages.
Future<JSString> preview(JSString data, JSFunction open) async {
  try {
    final bundle = jsonDecode(data.toDart) as Map;
    final state = verified(bundle)!;
    final manifest = SpaceManifest.fromJson(bundle['m'])!;
    final entries = (bundle['c'] as List)
        .map((e) => ControlEntry.fromJson(e)!)
        .toList();
    final sealed = GroupEpochRecipientEnvelope.fromJson(bundle['ke'])!;
    final descriptor = state.epochDescriptor!;
    if (sealed.recipient.hex != bundle['me'] ||
        !state.isMember(sealed.recipient) ||
        entries.any(
          (e) => !{
            ControlOp.createChannel,
            ControlOp.addMember,
            ControlOp.rotateEpoch,
          }.contains(e.op),
        ) ||
        entries.last.op != ControlOp.rotateEpoch ||
        !verifyGroupEpochEnvelope(descriptor: descriptor, envelope: sealed)) {
      return ''.toJS;
    }
    final raw = open.callAsFunction(null, sealed.sealed.toJS) as JSUint8Array;
    GroupOpenedEpochKey? key;
    final bytes = raw.toDart;
    try {
      key = decodeGroupEpochKeyPayload(bytes);
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
    if (key == null) return ''.toJS;
    try {
      if (key.groupId != manifest.groupId ||
          key.epoch != state.epoch ||
          key.keyCommitment != descriptor.keyCommitment) {
        return ''.toJS;
      }
      final texts = <Map<String, String>>[];
      var prev = '';
      for (final row in bundle['g'] as List) {
        final msg = GroupMessage.fromJson(row)!;
        final channel = state.channels[msg.channelId!.hex]!;
        if (msg.version != 2 ||
            msg.groupId != manifest.groupId ||
            msg.author != manifest.owner ||
            channel.archived ||
            channel.kind != SpaceChannelKind.text ||
            channel.access != SpaceChannelAccess.space ||
            msg.seq != texts.length ||
            msg.prevHash != prev ||
            msg.membershipEpoch != state.epoch ||
            msg.policyVersion != state.policyVersion ||
            msg.createdAtMs < entries.last.createdAtMs ||
            !verify(
              msg.authorPubKey.toJS,
              msg.canonicalBytes().toJS,
              msg.signature.toJS,
            ).toDart) {
          return ''.toJS;
        }
        final clear = await decryptGroupPayload(
          groupId: msg.groupId,
          membershipEpoch: state.epoch,
          author: msg.author,
          seq: msg.seq,
          prevHash: msg.prevHash,
          policyVersion: msg.policyVersion,
          createdAtMs: msg.createdAtMs,
          payload: msg.encryptedPayload!,
          epochKey: key.key,
        );
        try {
          final content = GroupMessageCleartext.decode(clear)!;
          if (content.deleteOf != null ||
              content.editOf != null ||
              content.attachment != null) {
            return ''.toJS;
          }
          texts.add({'channel': channel.name, 'body': content.body});
          prev = groupMessageHash(msg);
        } finally {
          clear.fillRange(0, clear.length, 0);
        }
      }
      return jsonEncode(texts).toJS;
    } finally {
      key.key.fillRange(0, key.key.length, 0);
    }
  } catch (_) {
    return ''.toJS;
  }
}

void main() {
  // A dedicated worker has no window. The package's default browser
  // backend probes window.isSecureContext, even for ChaCha20-Poly1305.
  Cryptography.instance = DartCryptography.defaultInstance;
  read = ((JSString data, JSFunction open) => preview(data, open).toJS).toJS;
  fold = evaluate.toJS;
}
