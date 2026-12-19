import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'dart:js_interop';

import 'package:crypto/crypto.dart' as digest;
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'device_roster.dart';
import 'package:xveil_browser/reaction_value.dart';

// ignore: avoid_relative_lib_imports
import '../../lib/domain/group_message.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/group_reaction.dart';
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
// ignore: avoid_relative_lib_imports
import '../../lib/domain/space_moderation.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/space_post.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/space_public_discussion.dart';

// ignore: avoid_relative_lib_imports
import '../../lib/core/ids.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/cloud_document.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/cloud_document_replication.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/cloud_document_envelope.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/cloud_document_payload.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/cloud_rich_text_crdt.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/cloud_collection_crdt.dart';

part 'cloud.dart';
part 'cloud_create.dart';
part 'feed.dart';
part 'public_comments.dart';
part 'reactions.dart';
part 'channel_control.dart';
part 'protected_channels.dart';

@JS('xveilFold')
external set fold(JSFunction value);

/// The viewer-aware form. A SEPARATE export with two required arguments: an
/// optional Dart parameter does not survive `toJS`, so a second JS argument was
/// silently dropped and every viewer got the unfiltered list. Measured before
/// this split: a removed member still saw the channel, and a malformed id was
/// accepted.
@JS('xveilFoldFor')
external set foldFor(JSFunction value);

@JS('xveilVerifyEntry')
external JSBoolean verify(
  JSUint8Array pk,
  JSUint8Array bytes,
  JSUint8Array sig,
);

// Allow one membership and one rotation per recipient plus channel controls.
const _controlLimit = 144;

GroupState? verified(Map bundle) {
  final manifest = SpaceManifest.fromJson(bundle['m']);
  final rows = bundle['c'] as List;
  if (manifest == null || !manifest.isSpace || rows.length > _controlLimit) {
    return null;
  }
  final entries = rows.map((entry) => ControlEntry.fromJson(entry)!).toList();
  final result = foldControlLog(
    owner: manifest.owner,
    entries: entries,
    initialName: manifest.name,
    initialDescription: manifest.description ?? '',
    verify: (entry) =>
        entry.groupId == manifest.groupId &&
        entry.isStructurallyValid &&
        (entry.author == manifest.owner
          ? verify(entry.authorPubKey.toJS, entry.canonicalBytes().toJS, entry.signature.toJS).toDart
          : (entry.op == ControlOp.checkpoint || _channelChange(entry)) &&
              verifyMember(entry.author.hex.toJS, entry.authorPubKey.toJS,
                  entry.canonicalBytes().toJS, entry.signature.toJS).toDart),
  );
  if (result.rejected.isNotEmpty || result.accepted.length != entries.length) {
    return null;
  }
  return result.state;
}

/// The channels a caller may see.
///
/// This form answers "which channels exist" and is kept unchanged for existing
/// callers. It is deliberately viewer-independent.
JSString evaluate(JSString data) => _channels(data, null);

/// The channels THIS member may see, so a role change or a removal changes the
/// answer. The viewer must be a current member and must hold `view` on the
/// channel. A malformed id is refused rather than treated as "no viewer": falling
/// back to the unfiltered list would hand a caller everything because it typo'd.
JSString evaluateFor(JSString data, JSString viewer) {
  final hex = viewer.toDart;
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hex)) return ''.toJS;
  return _channels(data, hex);
}

JSString _channels(JSString data, String? viewer) {
  try {
    final bundle = jsonDecode(data.toDart) as Map;
    final state = verified(bundle);
    if (state == null) return ''.toJS;
    NodeId? who;
    if (viewer != null) {
      who = NodeId.fromHex(viewer);
      // Distinguish an authenticated withdrawal from a broken log. The
      // journal needs the former to prevent replay of a previous grant.
      if (!state.isMember(who)) {
        final joined = (bundle['c'] as List).any(
          (entry) => entry['op'] == 'addMember' && entry['target'] == viewer,
        );
        return (joined ? 'removed' : '').toJS;
      }
    }
    final acl = who == null ? null : SpaceAcl(state);
    return jsonEncode([
      for (final channel in orderSpaceChannelsForDisplay(state.channels.values))
        if (!channel.archived &&
            channel.access == SpaceChannelAccess.space &&
            (acl == null ||
                acl.allows(
                  who!,
                  SpacePermission.view,
                  channelId: channel.channelId,
                )))
          {
            'id': channel.channelId.hex, 'name': channel.name,
            if (channel.kind == SpaceChannelKind.category) 'kind': 'category',
            if (channel.categoryId != null) 'category': channel.categoryId!.hex,
          },
    ]).toJS;
  } catch (_) {
    return ''.toJS;
  }
}

@JS('xveilRead')
external set read(JSFunction value);

/// Why the last read refused, or '' if it did not. Diagnostic only: it reports the
/// values the single decision in `preview` already used, so it cannot disagree with it.
/// A `print` inside the dart2wasm build is not visible through the node harness, which
/// is what left an earlier refusal undiagnosed.
@JS('xveilReadRefusal')
external set readRefusal(JSFunction value);

/// Set at each row refusal; read by the export above.
String? lastReadRefusal;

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
  // Cleared at entry: a stale reason from an earlier refused read must not be reported
  // after a later successful one. The declaration promises '' when nothing refused.
  lastReadRefusal = null;
  try {
    final bundle = jsonDecode(data.toDart) as Map;
    // These were bare `!` operators: a null here threw and the answer was empty with
    // no reason, which is what left a refusal undiagnosed. Each now says which input
    // was unusable. The decision is unchanged - an unusable input still refuses.
    final state = verified(bundle);
    if (state == null) {
      lastReadRefusal = 'control log did not verify';
      return ''.toJS;
    }
    final manifest = SpaceManifest.fromJson(bundle['m']);
    if (manifest == null) {
      lastReadRefusal = 'manifest did not parse';
      return ''.toJS;
    }
    final parsed = (bundle['c'] as List)
        .map((e) => ControlEntry.fromJson(e))
        .toList();
    if (parsed.isEmpty || parsed.any((e) => e == null)) {
      lastReadRefusal = 'a control entry did not parse';
      return ''.toJS;
    }
    final entries = parsed.cast<ControlEntry>();
    final sealed = GroupEpochRecipientEnvelope.fromJson(bundle['ke']);
    if (sealed == null) {
      lastReadRefusal = 'epoch envelope did not parse';
      return ''.toJS;
    }
    final descriptor = state.epochDescriptor;
    if (descriptor == null) {
      lastReadRefusal = 'the verified log establishes no epoch';
      return ''.toJS;
    }
    // Role changes may follow the current epoch without replacing its key.
    //
    // `setRole` is admitted because a role change does NOT change who may hold
    // the epoch key. Checked in the native grant tracker, not assumed: a grant is
    // established by addMember/unmute and cleared by mute/removeMember/ban/leave,
    // while `setRole` falls through with no effect on it
    // (group_service.dart:15740-15773 and 15824).
    //
    // Correcting an earlier wording here: a demotion does NOT change
    // `publishMessages`. That permission is role-independent
    // (group_policy.dart:404-410); role rank gates `managePosts`/`manageMembers`.
    //
    // Native removal and ban can carry a new epoch in the same signed
    // entry. The shared fold above drops stale key proposals. Require its
    // current descriptor and proof for a member of the resulting roster.
    const rekeys = {
      ControlOp.rotateEpoch,
      ControlOp.removeMember,
      ControlOp.ban,
    };
    bool deletion(ControlEntry e) =>
        e.op == ControlOp.moderate &&
        e.version == 8 &&
        ((e.moderationAction?.kind == SpaceModerationKind.deleteMessage &&
          {SpaceModerationReferenceKind.message, SpaceModerationReferenceKind.spacePostComment}
              .contains(e.moderationAction?.reference?.kind)) ||
         (e.moderationAction?.kind == SpaceModerationKind.deletePost &&
          e.moderationAction?.reference?.kind == SpaceModerationReferenceKind.spacePost));
    // A channel rotation leaves the space epoch and its time boundary intact.
    final epochRow = entries.lastWhere(
      (e) => e.op != ControlOp.setRole && e.op != ControlOp.checkpoint && !deletion(e) && !_channelChange(e),
    );
    if (sealed.recipient.hex != bundle['me'] ||
        !state.isMember(sealed.recipient) ||
        entries.any(
          (e) => !deletion(e) && !_channelChange(e) && !{
            ControlOp.checkpoint,
            ControlOp.addMember,
            ControlOp.setRole,
            ...rekeys,
          }.contains(e.op),
        ) ||
        !rekeys.contains(epochRow.op) ||
        !verifyGroupEpochEnvelope(descriptor: descriptor, envelope: sealed)) {
      lastReadRefusal = 'admission: recipient=${sealed.recipient.hex == bundle['me']} '
          'member=${state.isMember(sealed.recipient)} '
          'ops=${entries.map((e) => e.op.name).join(',')} '
          'lastRekeys=${rekeys.contains(epochRow.op)} '
          'envelope=${verifyGroupEpochEnvelope(descriptor: descriptor, envelope: sealed)}';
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
    final grants = <(String, int), _ChannelGrant>{};
    try {
      if (key.groupId != manifest.groupId ||
          key.epoch != state.epoch ||
          key.keyCommitment != descriptor.keyCommitment) {
        return ''.toJS;
      }
      await _openChannelGrants(bundle, entries, manifest, sealed.recipient, open, grants);
      final restricted = _visibleProtected(state, sealed.recipient, grants);
      // These signed deletions are permanent. Clock skew must not make
      // an accepted deletion disappear on the next offline read.
      final moderationTime = entries.where(deletion).fold<int>(
        0, (time, entry) => max(time, entry.createdAtMs),
      );
      final texts = <Map<String, dynamic>>[];
      final own = bundle['own'] as List;
      final rows = bundle['g'] as List;
      if (rows.length + own.length > 32) return ''.toJS;
      final acl = SpaceAcl(state);
      // Probe.dialog_capacity() live recipient sessions plus this author.
      const memberLimit = 64;
      final fitsAudience = state.members.length >= 2 && state.members.length <= memberLimit;
      final restrictedTargets = <String,List<String>>{};
      for (final entry in restricted.entries) {
        final id = entry.key;
        final epoch = state.protectedChannels[id]!.channelEpoch;
        final grant = grants[(id, epoch)]!;
        final recipients = grant.control.recipients;
        if (fitsAudience && recipients.length > 1 &&
            state.lifecycleTransitionHash == null &&
            acl.allows(sealed.recipient, SpacePermission.publishMessages,
              channelId: entry.value.channelId, atMs: DateTime.now().millisecondsSinceEpoch)) {
          restrictedTargets[id] = [
            for (final target in recipients)
              if (target != sealed.recipient) target.hex,
          ];
        }
      }
      final writable = {
        for (final id in restrictedTargets.keys) id: restricted[id]!,
        if (fitsAudience)
          for (final channel in state.channels.values)
            if (channel.kind == SpaceChannelKind.text &&
                channel.access == SpaceChannelAccess.space &&
                !channel.archived &&
                acl.allows(
                  sealed.recipient,
                  SpacePermission.publishMessages,
                  channelId: channel.channelId,
                ))
              channel.channelId.hex: channel,
      };
      final comments = <String,List<GroupMessage>>{};
      final moderatedComments = <GroupMessage>[];
      final ownPrevious = <String, String>{};

      // Each device owns its hash chains. Native writers allocate the next
      // number across all observed devices, including concurrent equal slots.
      final slots = <String, Set<int>>{};
      final sequences = <String, int>{};
      for (final mine in [false, true]) {
        final previous = <String, String>{};
        for (final row in mine ? own : rows) {
          // Why a row was refused, for the diagnostic export below. Reporting values
          // is not a second copy of the check: the condition below stays the only
          // decision. A `print` here is invisible through the node harness, which is
          // what left an earlier refusal undiagnosed.
          final msg = GroupMessage.fromJson(row)!;
          final postId = msg.spacePostId;
          final private = msg.isChannelEncrypted;
          final id = msg.channelId?.hex;
          final grant = private ? grants[(id!, msg.channelEpoch!)] : null;
          final channel = private ? restricted[id] : postId == null ? state.channels[id]! : null;
          final chain = postId == null ? msg.channelId!.hex : 'post:$postId';
          final author = msg.author.hex;
          final deviceKey = base64Encode(msg.authorPubKey);
          final writer = '$author/$deviceKey';
          final seq = sequences[writer] ?? 0;
          final scope = private ? '$writer/$chain/${msg.channelEpoch}' : '$writer/$chain';
          final pk = msg.authorPubKey.toJS;
          final payload = msg.canonicalBytes().toJS;
          final sig = msg.signature.toJS;
          if (msg.version != (private ? 3 : 2) ||
              (private && (grant == null || !grant.control.recipients.contains(msg.author) ||
                  grant.control.channel.kind != SpaceChannelKind.text ||
                  grant.control.channel.archived || msg.createdAtMs < grant.issued ||
                  (channel != null && !channel.sameIdentity(grant.control.channel)))) ||
              msg.groupId != manifest.groupId ||
              (msg.author == sealed.recipient && deviceKey == bundle['pk']) != mine ||
              !state.isMember(msg.author) ||
              !acl.allows(
                msg.author,
                SpacePermission.publishMessages,
                channelId: msg.channelId,
              ) ||
              (channel != null && (channel.kind != SpaceChannelKind.text ||
                  (!private && channel.access != SpaceChannelAccess.space))) ||
              msg.seq < seq || msg.seq >= 32 ||
              msg.prevHash != (previous[scope] ?? '') ||
              (!private && msg.membershipEpoch != state.epoch) ||
              msg.policyVersion != state.policyVersion ||
              (!mine && msg.createdAtMs < epochRow.createdAtMs) ||
              !(mine
                      ? verifyOwn(pk, payload, sig)
                      : msg.author == manifest.owner
                      ? verify(pk, payload, sig)
                      : verifyMember(author.toJS, pk, payload, sig))
                  .toDart) {
            lastReadRefusal = 'row v=${msg.version} gid=${msg.groupId == manifest.groupId} '
                'mine=$mine authorIsRecipient=${msg.author == sealed.recipient} '
                'member=${state.isMember(msg.author)} '
                'acl=${acl.allows(msg.author, SpacePermission.publishMessages, channelId: msg.channelId)} '
                'archived=${channel?.archived} kind=${channel?.kind} access=${channel?.access} '
                'seq=${msg.seq}/$seq prev=${msg.prevHash == (previous[scope] ?? '')} '
                'mep=${msg.membershipEpoch}/${state.epoch} pv=${msg.policyVersion}/${state.policyVersion} '
                'ts=${msg.createdAtMs}/${epochRow.createdAtMs} '
                'sig=${(mine ? verifyOwn(pk, payload, sig) : msg.author == manifest.owner ? verify(pk, payload, sig) : verifyMember(author.toJS, pk, payload, sig)).toDart}';
            return ''.toJS;
          }
          // A moderated row still authenticates its successor. Do not
          // decrypt or expose its body or offer a download for it.
          sequences[writer] = msg.seq + 1;
          (slots[author] ??= <int>{}).add(msg.seq);
          previous[scope] = groupMessageHash(msg);
          if (mine) {
            ownPrevious[private ? '$chain/${msg.channelEpoch}' : chain] = previous[scope]!;
          }
          // A cached historical grant alone never authorizes a preview.
          if (private && channel == null) continue;
          if (channel != null) {
            // Retain authenticated predecessors for other channels and
            // unarchiving, without opening hidden attachments or text.
            if (channel.archived ||
                !acl.allows(sealed.recipient, SpacePermission.view,
                    channelId: channel.channelId)) {
              continue;
            }
            final visible = switch (channel.history) {
              SpaceChannelHistory.fromJoin =>
                msg.createdAtMs > state.memberOf(sealed.recipient)!.joinedAtMs,
              SpaceChannelHistory.since => msg.createdAtMs >= channel.historySinceMs!,
              SpaceChannelHistory.full => true,
            };
            if (!visible) continue;
          }
          if (state.isModeratedContentRemoved(
            kind: postId == null ? SpaceModerationReferenceKind.message
                : SpaceModerationReferenceKind.spacePostComment,
            author: msg.author,
            seq: msg.seq,
            channelId: msg.channelId,
            atMs: moderationTime,
          )) {
            if (postId != null) moderatedComments.add(msg);
            continue;
          }
          final clear = private ? await decryptSpaceChannelMessagePayload(
            spaceId: msg.groupId,
            channelId: msg.channelId!,
            channelEpoch: msg.channelEpoch!,
            author: msg.author,
            seq: msg.seq,
            prevHash: msg.prevHash,
            policyVersion: msg.policyVersion,
            createdAtMs: msg.createdAtMs,
            payload: msg.encryptedPayload!,
            channelKey: grant!.key,
          ) : await decryptGroupPayload(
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
            if (postId != null) {
              if (content.attachment != null && !content.attachment!.isReferenceStructurallyValid) {
                return ''.toJS;
              }
              (comments[postId] ??= []).add(msg.withDecryptedContent(content));
              continue;
            }
            // Native channel messages cannot contain comment mutations.
            if (content.deleteOf != null || content.editOf != null) {
              return ''.toJS;
            }
            // An INLINE attachment carries its own bytes, so it needs no media
            // path and can be shown. Reference attachments are resolved by
            // the conversation only after a user request to the holder.
            //
            // DEMONSTRATED ON THE WIRE. The shape has a requirement that was found by
            // asking the codec after a stand stage failed: the legacy inline form
            // needs POSITIVE width and height (media_object.dart:77-83), so it is
            // image-shaped. A file with no dimensions encodes as v=1 + att with
            // w=0,h=0 and the native decoder refuses it, which fails the WHOLE
            // channel read rather than just that row.
            //
            // An earlier comment here claimed an encoder/decoder version mismatch.
            // That was invented from a partial read and withdrawn: v is 2 only for
            // reference media, and inline encodes as v=1, which the decoder accepts.
            // See browser/tool/att_codec_probe.dart for both cases side by side.
            //
            // Bounded here as well as by the row limit: 128 KiB decoded, matching
            // the direct-message file ceiling, and the base64 must decode to what
            // it claims. A hostile row must not be able to make this allocate on
            // its own say-so.
            Map<String, dynamic>? attachment;
            if (content.attachment != null) {
              final media = content.attachment!;
              final inline = media.inlinePreviewB64;
              if (inline == null || inline.isEmpty) {
                // A REFERENCE attachment: the bytes are external. The row stays
                // readable and the reference is surfaced as a descriptor, because
                // dropping the row hid the whole channel. No bytes are claimed -
                // 'data' is absent until a fetch actually completes, and the
                // admission half of that fetch is src/group-content.js.
                final cid = media.contentId;
                if (cid == null || !RegExp(r'^[0-9a-f]{64}$').hasMatch(cid)) {
                  lastReadRefusal = 'reference attachment without a valid content id';
                  return ''.toJS;
                }
                attachment = {
                  'name': media.name ?? 'attachment.bin',
                  'mime': media.mimeType ?? 'application/octet-stream',
                  'cid': cid,
                  'reference': true,
                  // Native holders check the current grant even for historical rows.
                  if (private) ...{
                    'channelId': id,
                    'channelEpoch': state.protectedChannels[id]!.channelEpoch,
                  },
                };
              } else {
                if (inline.length > 4 * (128 * 1024 ~/ 3) + 4) {
                  lastReadRefusal = 'inline attachment base64 too long';
                  return ''.toJS;
                }
                final Uint8List bytes;
                try {
                  bytes = base64.decode(inline);
                } catch (_) {
                  lastReadRefusal = 'inline attachment base64 does not decode';
                  return ''.toJS;
                }
                if (bytes.isEmpty || bytes.length > 128 * 1024) {
                  lastReadRefusal = 'inline attachment size ${bytes.length} out of bounds';
                  return ''.toJS;
                }
                attachment = {
                  'name': (media.name ?? 'attachment.bin'),
                  'mime': media.mimeType ?? 'application/octet-stream',
                  'size': bytes.length,
                  'data': inline,
                };
              }
            }

            texts.add({
              'id': msg.ref,
              'channel': channel!.channelId.hex,
              // Protected attachments carry the current grant separately.
              if (private) 'protected': true,
              if (!private) 'epoch': msg.membershipEpoch,
              'body': content.body,
              'mine': msg.author == sealed.recipient,
              'author': author,
              'owner': msg.author == manifest.owner,
              'ts': msg.createdAtMs,
              'attachment': ?attachment,
            });
          } finally {
            clear.fillRange(0, clear.length, 0);
          }
        }
      }
      for (final seen in slots.values) {
        // A signed restricted channel can consume author slots hidden
        // from this reader. The per-channel predecessor is still mandatory.
        if (state.protectedChannels.isEmpty &&
            seen.reduce(max) + 1 != seen.length) {
          return ''.toJS;
        }
      }
      texts.sort((a, b) => (a['ts'] as int).compareTo(b['ts'] as int));
      // Bind drafts to the verified readership. A different epoch can
      // retain the same members after a removal and re-grant. Check before
      // either signing path, including submissions queued during a refresh.
      final audience = digest.sha256.convert(utf8.encode(jsonEncode([
        manifest.groupId.hex,
        manifest.visibility?.name,
        sealed.recipient.hex,
        state.epoch,
        descriptor.keyCommitment,
        state.policyVersion,
        state.members.keys.toList()..sort(),
        entries.where(_channelChange).map(controlEntryHash).toList(),
      ]))).toString();
      if (bundle['draft'] != null && bundle['draft']['audience'] != audience) {
        lastReadRefusal = 'community audience changed';
        return ''.toJS;
      }
      final result = <String, dynamic>{'messages': texts, 'audience': audience};
      if (restricted.isNotEmpty) {
        result['protectedChannels'] = [
          for (final channel in orderSpaceChannelsForDisplay(restricted.values))
            {'id': channel.channelId.hex, 'name': channel.name, 'protected': true},
        ];
      }
      if (state.members.length > memberLimit) result['tooLarge'] = true;
      final projections = _publicComments(bundle, manifest, comments, moderatedComments);
      if (bundle['p'] != null) {
        final posts = await _feed(bundle, manifest, entries, state,
            sealed.recipient, key.key, moderationTime);
        for (final post in posts) {
          post['comments'] = _discussion(
            comments[post['id']] ?? [], sealed.recipient, bundle['pk'], projections,
          );
        }
        result['posts'] = posts;
      }
      if (bundle['r'] != null || bundle['pr'] != null) {
        result['keepReactions'] = await _readReactions(bundle, manifest, state, key.key,
            sealed.recipient, bundle['pk'], epochRow.createdAtMs,
            texts.where((item) => item['protected'] != true).toList(),
            result['posts'] ?? <Map<String, dynamic>>[]);
      }
      final managing = bundle['draft']?['manageChannel'] == true;
      if (fitsAudience && entries.length < _controlLimit &&
          state.lifecycleTransitionHash == null &&
          acl.allows(sealed.recipient, SpacePermission.manageChannels)) {
        result['manageChannels'] = [
          for (final channel in orderSpaceChannelsForDisplay(state.channels.values))
            if ((channel.kind == SpaceChannelKind.text || channel.kind == SpaceChannelKind.category) &&
                channel.access == SpaceChannelAccess.space &&
                acl.allows(sealed.recipient, SpacePermission.manageChannels,
                  channelId: channel.channelId, categoryId: channel.categoryId))
              {
                ...channel.toJson(),
                if (channel.kind == SpaceChannelKind.category && state.channels.values
                    .any((c) => c.categoryId == channel.channelId && !c.archived))
                  'hasChildren': true,
                if (channel.categoryId != null && state.channels[channel.categoryId!.hex]?.archived == true)
                  'parentArchived': true,
              },
        ];
        result['targets'] = state.members.keys
            .where((id) => id != sealed.recipient.hex).toList();
        if (managing) {
          result['channelControl'] = _channelControl(bundle['draft'], manifest,
              state, entries, sealed.recipient, bundle['pk']);
          return jsonEncode(result).toJS;
        }
      } else if (managing) {
        return ''.toJS;
      }
      final reacting = bundle['draft']?['reaction'] == true;
      if (state.lifecycleTransitionHash == null &&
          fitsAudience &&
          acl.allows(sealed.recipient, SpacePermission.publishMessages,
              atMs: DateTime.now().millisecondsSinceEpoch)) {
        result['react'] = true;
        result['targets'] = state.members.keys
            .where((id) => id != sealed.recipient.hex).toList();
        if (reacting) {
          result['reactionRow'] = await _react(bundle['draft'], bundle, result,
              manifest, state, key.key, sealed.recipient, epochRow.createdAtMs);
          return jsonEncode(result).toJS;
        }
      } else if (reacting) {
        return ''.toJS;
      }
      if (entries.length < _controlLimit && (bundle['p']?.length ?? 0) < 32 &&
          fitsAudience &&
          acl.allows(sealed.recipient, SpacePermission.view)) {
        result['publish'] = acl.allows(sealed.recipient, SpacePermission.publishPosts,
              atMs: DateTime.now().millisecondsSinceEpoch);
        result['removePost'] = true;
        result['public'] = manifest.visibility == SpaceVisibility.public;
        result['targets'] = state.members.keys
            .where((id) => id != sealed.recipient.hex).toList();
        if (bundle['draft']?['post'] == true) {
          final draft = bundle['draft'] as Map;
          if (draft['operation'] != 'delete' && result['publish'] != true) {
            return ''.toJS;
          }
          if (draft['operation'] != 'publish') {
            // Validate against the verified current feed again after the
            // dialog closes. Never edit a hidden, foreign or stale revision.
            if (draft['revision'] is! int ||
                !(result['posts'] as List).any((post) =>
                    post['id'] == draft['target'] &&
                    post['author'] == sealed.recipient.hex &&
                    post['revision'] == draft['revision'])) {
              return ''.toJS;
            }
          }
          result.addAll(await _publish(bundle, manifest, entries, state,
              sealed.recipient, key.key));
        }
      }
      final canComment = fitsAudience &&
          (result['posts'] as List?)?.isNotEmpty == true &&
          acl.allows(sealed.recipient, SpacePermission.publishMessages);
      if ((writable.isNotEmpty || canComment) && rows.length + own.length < 32) {
        result['comment'] = canComment;
        result['write'] = writable.keys.toList();
        if (restrictedTargets.isNotEmpty) result['restrictedTargets'] = restrictedTargets;
        result['targets'] = state.members.keys
            .where((id) => id != sealed.recipient.hex)
            .toList();
        if (bundle['draft'] != null && bundle['draft']['post'] != true) {
          final draft = bundle['draft'] as Map;
          final postId = draft['comment'] as String?;
          final channel = postId == null ? writable[draft['channel']]! : null;
          if (postId != null && (!canComment || draft['channel'] != null ||
              draft['image'] != null ||
              !(result['posts'] as List).any((post)=>post['id']==postId))) {
            return ''.toJS;
          }
          final text = (draft['body'] as String).trim();
          final action = draft['operation'] as String?;
          final target = draft['target'] as String?;
          final publish = draft['publicComment'] == true;
          if (publish &&
              (postId == null ||
                  manifest.visibility != SpaceVisibility.public ||
                  state.lifecycleTransitionHash != null ||
                  !(result['posts'] as List).any(
                    (p) => p['id'] == postId && p['public'] == true,
                  ))) {
            return ''.toJS;
          }
          if (action != null) {
            if (postId == null || target == null || !{'reply','edit','delete'}.contains(action)) {
              return ''.toJS;
            }
            final post = (result['posts'] as List).singleWhere((p)=>p['id']==postId);
            final root = (post['comments'] as List).singleWhere((c)=>c['id']==target);
            final wasPublic = root['public'] == true;
            if (action == 'reply' ? publish && !wasPublic : publish != wasPublic) {
              return ''.toJS;
            }
            if (action != 'reply' && (root['mine'] != true ||
                root['revision'] is! int || root['revision'] != draft['revision'])) {
              return ''.toJS;
            }
          } else if (target != null) {
            return ''.toJS;
          }
          MediaObject? attachment;
          if (draft['image'] case final Map image) {
            final width = image['width'] as int;
            final height = image['height'] as int;
            final data = image['data'] as String;
            if (width < 1 || height < 1 || width > 640 || height > 640 ||
                data.length > 16384 || !data.startsWith('/9j/') ||
                base64Encode(base64Decode(data)) != data) {
              return ''.toJS;
            }
            attachment = MediaObject(
              kind: 'image', name: 'image.jpg', mimeType: 'image/jpeg',
              width: width, height: height, inlinePreviewB64: data,
            );
          } else if (draft['image'] != null) {
            return ''.toJS;
          }
          if ((text.isEmpty && attachment == null) != (action == 'delete') ||
              utf8.encode(text).length > 1024) {
            return ''.toJS;
          }
          final used = slots[sealed.recipient.hex];
          final seq = used == null ? 0 : used.reduce(max) + 1;
          if (seq >= 32) return ''.toJS;
          // The author sequence spans all channels, the hash chain does not.
          final chain = postId == null ? channel!.channelId.hex : 'post:$postId';
          final epoch = restrictedTargets.containsKey(chain)
              ? state.protectedChannels[chain]!.channelEpoch : null;
          final prev = ownPrevious[epoch == null ? chain : '$chain/$epoch'] ?? '';
          final now = DateTime.now().millisecondsSinceEpoch;
          if (epoch != null) {
            if (now < grants[(chain, epoch)]!.issued) return ''.toJS;
            result['targets'] = restrictedTargets[chain]!;
          }
          final clear = GroupMessageCleartext(
            body: text, attachment: attachment,
            replyTo: action=='reply'?target:null,
            editOf: action=='edit'?target:null,
            deleteOf: action=='delete'?target:null,
          ).encode();
          try {
            final encrypted = epoch != null ? await encryptSpaceChannelMessagePayload(
              spaceId: manifest.groupId,
              channelId: channel!.channelId,
              channelEpoch: epoch,
              author: sealed.recipient,
              seq: seq,
              prevHash: prev,
              policyVersion: state.policyVersion,
              createdAtMs: now,
              clearText: clear,
              channelKey: grants[(chain, epoch)]!.key,
            ) : await encryptGroupPayload(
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
              channelId: channel?.channelId,
              spacePostId: postId,
              author: sealed.recipient,
              seq: seq,
              prevHash: prev,
              body: '',
              version: epoch == null ? 2 : 3,
              channelEpoch: epoch,
              membershipEpoch: epoch == null ? state.epoch : null,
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
            if (publish) {
              result['projection'] = _signProjection(signed, text, action, target, projections);
            }
          } finally {
            clear.fillRange(0, clear.length, 0);
          }
        }
      }
      return jsonEncode(result).toJS;
    } finally {
      for (final grant in grants.values) {
        grant.key.fillRange(0, grant.key.length, 0);
      }
      key.key.fillRange(0, key.key.length, 0);
    }
  } catch (e, st) {
    // An exception here previously vanished into an empty answer, which is what left
    // a refusal undiagnosed. Report it; the answer stays empty and unchanged.
    lastReadRefusal = 'threw: $e\n${st.toString().split('\n').take(4).join(' | ')}';
    return ''.toJS;
  }
}

void main() {
  registerDeviceRoster();
  // A dedicated worker has no window. The package's default browser
  // backend probes window.isSecureContext, even for ChaCha20-Poly1305.
  Cryptography.instance = DartCryptography.defaultInstance;
  read = ((JSString data, JSFunction open) => preview(data, open).toJS).toJS;
  readRefusal = (() => (lastReadRefusal ?? '').toJS).toJS;
  cloud = ((JSString data, JSFunction open) => note(data, open).toJS).toJS;
  fold = evaluate.toJS;
  foldFor = evaluateFor.toJS;
}
