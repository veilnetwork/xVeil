import 'dart:convert';
import 'dart:typed_data';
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

@JS('xveilVerifyOwn')
external JSBoolean verifyOwn(
  JSUint8Array pk,
  JSUint8Array bytes,
  JSUint8Array sig,
);

@JS('xveilVerifyMember')
external JSBoolean verifyMember(
  JSString author,
  JSUint8Array pk,
  JSUint8Array bytes,
  JSUint8Array sig,
);

@JS('xveilSignRow')
external JSUint8Array signRow(JSUint8Array bytes);

// Verify both participants' independent chains from their first rows. Do not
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
      final texts = <Map<String, dynamic>>[];
      final own = bundle['own'] as List;
      final rows = bundle['g'] as List;
      if (rows.length + own.length > 32) return ''.toJS;
      final acl = SpaceAcl(state);
      final writable =
          state.members.length >= 2 &&
          state.members.length <= 9 &&
          state.channels.length == 1 &&
          state.channels.values.single.kind == SpaceChannelKind.text &&
          state.channels.values.single.access == SpaceChannelAccess.space &&
          !state.channels.values.single.archived &&
          acl.allows(
            sealed.recipient,
            SpacePermission.publishMessages,
            channelId: state.channels.values.single.channelId,
          );

      for (final mine in [false, true]) {
        if (mine && own.isNotEmpty && !writable) return ''.toJS;
        final sequences = <String, int>{};
        final previous = <String, String>{};
        for (final row in mine ? own : rows) {
          final msg = GroupMessage.fromJson(row)!;
          final channel = state.channels[msg.channelId!.hex]!;
          final author = msg.author.hex;
          final seq = sequences[author] ?? 0;
          final scope = '$author/${msg.channelId!.hex}';
          final pk = msg.authorPubKey.toJS;
          final payload = msg.canonicalBytes().toJS;
          final sig = msg.signature.toJS;
          if (msg.version != 2 ||
              msg.groupId != manifest.groupId ||
              (msg.author == sealed.recipient) != mine ||
              !state.isMember(msg.author) ||
              !acl.allows(
                msg.author,
                SpacePermission.publishMessages,
                channelId: msg.channelId,
              ) ||
              channel.archived ||
              channel.kind != SpaceChannelKind.text ||
              channel.access != SpaceChannelAccess.space ||
              msg.seq != seq ||
              msg.prevHash != (previous[scope] ?? '') ||
              msg.membershipEpoch != state.epoch ||
              msg.policyVersion != state.policyVersion ||
              (!mine && msg.createdAtMs < entries.last.createdAtMs) ||
              !(mine
                      ? verifyOwn(pk, payload, sig)
                      : msg.author == manifest.owner
                      ? verify(pk, payload, sig)
                      : verifyMember(author.toJS, pk, payload, sig))
                  .toDart) {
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

            sequences[author] = seq + 1;
            texts.add({
              'channel': channel.name,
              'body': content.body,
              'mine': mine,
              'author': author,
              'owner': msg.author == manifest.owner,
              'ts': msg.createdAtMs,
            });
            previous[scope] = groupMessageHash(msg);
          } finally {
            clear.fillRange(0, clear.length, 0);
          }
        }
      }
      texts.sort((a, b) => (a['ts'] as int).compareTo(b['ts'] as int));
      final result = <String, dynamic>{'messages': texts};
      if (writable && texts.length < 32) {
        final channel = state.channels.values.single;
        result['write'] = channel.name;
        result['targets'] = state.members.keys
            .where((id) => id != sealed.recipient.hex)
            .toList();
        if (bundle['draft'] != null) {
          final text = (bundle['draft'] as String).trim();
          if (text.isEmpty || utf8.encode(text).length > 1024) return ''.toJS;
          final seq = own.length;
          final prev = seq == 0
              ? ''
              : groupMessageHash(GroupMessage.fromJson(own.last)!);
          final now = DateTime.now().millisecondsSinceEpoch;
          final clear = GroupMessageCleartext(body: text).encode();
          try {
            final encrypted = await encryptGroupPayload(
              groupId: manifest.groupId,
              membershipEpoch: state.epoch,
              author: sealed.recipient,
              seq: seq,
              prevHash: prev,
              policyVersion: state.policyVersion,
              createdAtMs: now,
              clearText: clear,
              epochKey: key.key,
            );
            final unsigned = GroupMessage(
              groupId: manifest.groupId,
              channelId: channel.channelId,
              author: sealed.recipient,
              seq: seq,
              prevHash: prev,
              body: '',
              version: 2,
              membershipEpoch: state.epoch,
              encryptedPayload: encrypted,
              policyVersion: state.policyVersion,
              createdAtMs: now,
              signature: Uint8List(0),
            );
            final signature = signRow(unsigned.canonicalBytes().toJS).toDart;
            final signed = unsigned.withSignature(
              signature,
              base64Decode(bundle['pk']),
            );
            if (!verifyOwn(
              signed.authorPubKey.toJS,
              signed.canonicalBytes().toJS,
              signed.signature.toJS,
            ).toDart) {
              return ''.toJS;
            }
            result['row'] = signed.toJson();
          } finally {
            clear.fillRange(0, clear.length, 0);
          }
        }
      }
      return jsonEncode(result).toJS;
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
