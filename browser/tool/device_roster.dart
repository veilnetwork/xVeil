// ignore_for_file: avoid_relative_lib_imports
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../lib/core/ids.dart';
import '../../lib/domain/group.dart';
import '../../lib/domain/group_message.dart';
import '../../lib/domain/device_sync.dart';
import '../../lib/domain/cloud.dart';
import '../../lib/crypto/blake3.dart';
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

@JS('xveilDeviceHistory')
external set _history(JSFunction fn);

void registerDeviceRoster() {
  _history = _readHistory.toJS;
  _roster = _verify.toJS;
}

// A fresh check of the signed identity document is also required by the
// transport. This verifies the independent group authority and its log.
JSString _verify(JSString json, JSUint8Array anchor, JSUint8Array device) =>
    _membership(json, anchor, device, allowRemoval: false);

JSString _membership(
  JSString json,
  JSUint8Array anchor,
  JSUint8Array device, {
  required bool allowRemoval,
}) {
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
    if (me == m.owner) return ''.toJS;
    if (!result.state.isMember(me)) {
      if (!allowRemoval ||
          !entries.any(
            (e) => e.target == me && e.op == ControlOp.removeMember,
          )) {
        return ''.toJS;
      }
      return '{"removed":true}'.toJS;
    }
    return jsonEncode({
      'members': result.state.members.keys.toList(),
      'pv': result.state.policyVersion,
      'chain': entries.map(controlEntryHash).toList(),
    }).toJS;
  } catch (_) {
    return ''.toJS;
  }
}

// Device journals use a distinct sequence per writer key and no previous
// hash. Verify the signed original before reading its mirror or tombstone.
JSString _readHistory(
  JSString input,
  JSUint8Array anchor,
  JSUint8Array device,
  JSString identity,
  JSFunction active,
) {
  try {
    final roster = _membership(
      input,
      anchor,
      device,
      allowRemoval: true,
    ).toDart;
    if (roster.isEmpty) return ''.toJS;
    final status = jsonDecode(roster);
    if (status['removed'] == true) {
      return '{"rows":[],"chats":{},"removed":true}'.toJS;
    }
    final members = (status['members'] as List).toSet();
    final own = identity.toDart;
    final bundle = jsonDecode(input.toDart) as Map;
    final rows = bundle['g'] as List;
    final gid = bundle['m']['gid'];
    if (rows.length > 4096) return ''.toJS;
    final accepted = <String, Map<String, dynamic>>{};
    final cloud = <DeviceSyncEvent>[];
    int? nextCloudCheck;
    final holders = <(String, String, int), String>{};
    final localNames = <(String, String, int), String>{};
    final chats = <String, List<DeviceSyncEvent>>{};
    final files = Map<DeviceSyncEvent, String>.identity();
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final raw in rows) {
      final row = GroupMessage.fromJson(raw);
      if (row == null ||
          row.groupId.hex != gid ||
          row.version != 1 ||
          row.channelId != null ||
          row.spacePostId != null ||
          row.prevHash.isNotEmpty ||
          row.authorPubKey.length != 32 ||
          row.signature.length != 64 ||
          row.seq < 0) {
        return ''.toJS;
      }
      final writer = blake3Hash(row.authorPubKey);
      final writerId = hexOfBytes(writer);
      final self = writerId == hexOfBytes(device.toDart);
      if (self && row.author.hex != own) continue;
      if ((row.author.hex != own && row.author.hex != writerId) ||
          !members.contains(row.author.hex) ||
          (!self &&
              !(active.callAsFunction(null, row.authorPubKey.toJS) as JSBoolean)
                  .toDart) ||
          !verify(
            'ed25519'.toJS,
            writer.toJS,
            row.authorPubKey.toJS,
            row.canonicalBytes().toJS,
            row.signature.toJS,
          ).toDart) {
        return ''.toJS;
      }
      final event = DeviceSyncEvent.fromBody(row.body, requireV1: true);
      if (event == null) continue;
      final item = CloudItem.fromEvent(event);
      final isCloud = item != null || CloudFolder.fromEvent(event) != null;
      if (self && !isCloud) continue;
      if (!isCloud &&
          !const {
            DeviceSyncKind.msgMirror,
            DeviceSyncKind.msgEdit,
            DeviceSyncKind.msgGone,
          }.contains(event.kind) &&
          deviceMessageDeletionBatch(event) == null) {
        continue;
      }
      final index = '$writerId/${row.seq}';
      final prior = accepted[index];
      if (prior != null && prior['sig'] != raw['sig']) return ''.toJS;
      accepted[index] = row.toJson();
      if (isCloud) {
        if (deviceSyncEffectiveAt(event, now)) {
          cloud.add(event);
          if (item != null &&
              !item.deleted &&
              row.attachment?.kind == 'cloud' &&
              row.attachment?.contentId == item.contentId) {
            // The original manifest name is bound into the CID. A rename or
            // another device advertising a copy must not retire local bytes.
            final key = (item.id, item.contentId!, item.revision);
            if (self) localNames.putIfAbsent(key, () => item.name);
            if (self || !localNames.containsKey(key)) holders[key] = writerId;
          }
        } else {
          final due = event.tsMs - kDeviceSyncClockSkew.inMilliseconds;
          if (nextCloudCheck == null || due < nextCloudCheck) {
            nextCloudCheck = due;
          }
        }
        continue;
      }
      final cid = event.payload['cid'];
      if (event.kind == DeviceSyncKind.msgMirror &&
          cid is String &&
          RegExp(r'^[a-f0-9]{64}$').hasMatch(cid) &&
          row.attachment?.contentId == cid) {
        files[event] = writerId;
      }
      final peer = event.payload['peer'];
      if (peer is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(peer)) {
        return ''.toJS;
      }
      if (deviceSyncEffectiveAt(event, now)) (chats[peer] ??= []).add(event);
    }
    final display = <String, List<Map<String, dynamic>>>{};
    for (final chat in chats.entries) {
      final folded = foldDeviceSync(chat.value);
      final gone = <String>{};
      for (final event in chat.value) {
        if (deviceMessageDeletionPeer(event) == chat.key) gone.add(event.key);
        final batch = deviceMessageDeletionBatch(event);
        if (batch?.peer == chat.key) gone.addAll(batch!.ids);
      }
      final messages = <Map<String, dynamic>>[];
      for (final e in folded.values) {
        if (e.kind != DeviceSyncKind.msgMirror || gone.contains(e.key)) {
          continue;
        }
        final edit = folded[(DeviceSyncKind.msgEdit, e.key)];
        final body = edit == null
            ? e.payload['body']
            : deviceMessageEdit(edit)?.body;
        if (body is! String ||
            (body.isEmpty && !files.containsKey(e)) ||
            (e.payload['cid'] != null && !files.containsKey(e)) ||
            !const ['incoming', 'outgoing'].contains(e.payload['dir'])) {
          continue;
        }
        messages.add({
          's': e.tsMs,
          'mine': e.payload['dir'] == 'outgoing',
          'b': body,
          if (files.containsKey(e)) ...{
            'cid': e.payload['cid'],
            'source': files[e],
            'name': e.payload['fname'] is String ? e.payload['fname'] : '',
          },
        });
      }
      messages.sort((a, b) => (a['s'] as int).compareTo(b['s'] as int));
      if (messages.isNotEmpty) display[chat.key] = messages;
    }
    return jsonEncode({
      'rows': accepted.values.toList(),
      'cloud': _cloudIndex(cloud, holders, localNames),
      'deletions': [
        for (final item in foldCloudTombstones(cloud).values)
          {'id': item.id, 'revision': item.revision, 'modified': item.modifiedAtMs},
      ],
      'deferredCloud': nextCloudCheck != null,
      'nextCloudCheck': ?nextCloudCheck,
      'chats': display,
      'pv': status['pv'],
      'members': status['members'],
    }).toJS;
  } catch (_) {
    return ''.toJS;
  }
}

// Derived from the signed journal on every open. Never persist a separate
// plaintext index or grant downloads for a superseded revision.
List<Map<String, dynamic>> _cloudIndex(
  List<DeviceSyncEvent> events,
  Map<(String, String, int), String> holders,
  Map<(String, String, int), String> localNames,
) {
  final folders = foldCloudFolders(events);
  final parents = cloudFolderParents(folders);
  final heads = foldCloudNoteHeads(events);
  return [
    for (final folder in folders.values)
      if (!folder.deleted)
        {
          'type': 'folder',
          'id': folder.id,
          'name': folder.name,
          'parent': parents[folder.id],
          'created': folder.createdAtMs,
          'modified': folder.modifiedAtMs,
          'revision': folder.revision,
        },
    for (final winner in foldCloudItems(events).values)
      if (!winner.deleted)
        for (final item in heads[winner.id] ?? [winner])
          {
            'id': item.id,
            'type': item.kind.name,
            'name': item.name,
            'parent': nearestLiveCloudFolder(folders, item.folderId),
            'size': item.size,
            'revision': item.revision,
            'created': item.createdAtMs,
            'modified': item.modifiedAtMs,
            'cid': item.contentId,
            'source': holders[(item.id, item.contentId!, item.revision)],
            'manifestName': ?localNames[(item.id, item.contentId!, item.revision)],
            'mime': ?item.mime,
            'thumb': ?item.thumbContentId,
            'conflict': (heads[item.id]?.length ?? 0) > 1,
          },
  ];
}
