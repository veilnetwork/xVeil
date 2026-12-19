part of 'space_policy.dart';

typedef _ChannelGrant = ({
  SpaceChannelControlCleartext control,
  Uint8List key,
  int issued,
});

// Only the outgoing row in this scope needs to follow its signed grant.
// Never adjust the device clock, credential checks or another conversation.
int _channelTimestamp(int epochStart, _ChannelGrant? grant) {
  final local = DateTime.now().millisecondsSinceEpoch;
  final start = max(epochStart, grant?.issued ?? 0);
  if (start > local + 5000) throw const FormatException('epoch');
  return max(local, start);
}

// Bind each seal to the author of the verified control. The callback
// authenticates that issuer independently of the current dialog.
Future<void> _openChannelGrants(
  Map bundle,
  List<ControlEntry> entries,
  SpaceManifest manifest,
  NodeId viewer,
  JSFunction open,
  Map<(String, int), _ChannelGrant> grants,
) async {
  final envelopes = bundle['cke'] as List? ?? const [];
  if (envelopes.length > _controlLimit) throw const FormatException();
  final issuers = {
    for (final entry in entries)
      if (entry.channelControl case final control?)
        (control.channelId.hex, control.channelEpoch): entry,
  };
  // A native delta can carry the full seal set. Verify every proof, but
  // open only the envelope for this identity and require a matching scope.
  final recipients = <(String, int), Map<int, NodeId>>{};
  for (final row in envelopes) {
    final envelope = GroupEpochRecipientEnvelope.fromJson(row)!;
    final id = envelope.groupId.hex;
    final slot = (id, envelope.epoch);
    final entry = issuers[slot]!;
    final control = entry.channelControl!;
    final roster = recipients.putIfAbsent(slot, () => {});
    if (roster.containsKey(envelope.index) ||
        !verifyGroupEpochEnvelope(
          descriptor: control.keyDescriptor,
          envelope: envelope,
        )) {
      throw const FormatException('channel envelope');
    }
    roster[envelope.index] = envelope.recipient;
    if (envelope.recipient != viewer) continue;
    if (grants.containsKey(slot)) throw const FormatException();
    final raw =
        (open.callAsFunction(null, envelope.sealed.toJS, entry.author.hex.toJS)
                as JSUint8Array)
            .toDart;
    GroupOpenedEpochKey? opened;
    Uint8List? bytes;
    try {
      opened = decodeGroupEpochKeyPayload(raw)!;
      if (opened.groupId != envelope.groupId ||
          opened.epoch != envelope.epoch ||
          opened.keyCommitment != control.keyDescriptor.keyCommitment) {
        throw const FormatException('channel scope');
      }
      bytes = await decryptSpaceChannelControlPayload(
        spaceId: manifest.groupId,
        channelId: envelope.groupId,
        channelEpoch: envelope.epoch,
        keyCommitment: opened.keyCommitment,
        author: entry.author,
        policyVersion: entry.policyVersion,
        createdAtMs: entry.createdAtMs,
        payload: control.encryptedControl,
        channelKey: opened.key,
      );
      final decoded = SpaceChannelControlCleartext.decode(bytes)!;
      final channel = decoded.channel;
      if (channel.spaceId != manifest.groupId ||
          channel.channelId != envelope.groupId ||
          channel.access != SpaceChannelAccess.restricted ||
          channel.kind == SpaceChannelKind.category ||
          channel.categoryId != null ||
          channel.isDefault ||
          !decoded.recipients.contains(viewer) ||
          decoded.recipients.length != control.keyDescriptor.recipientCount) {
        throw const FormatException('channel identity');
      }
      grants[slot] = (
        control: decoded,
        key: opened.key,
        issued: entry.createdAtMs,
      );
    } finally {
      if (!grants.containsKey(slot)) {
        opened?.key.fillRange(0, opened.key.length, 0);
      }
      bytes?.fillRange(0, bytes.length, 0);
      raw.fillRange(0, raw.length, 0);
    }
  }
  for (final scope in recipients.entries) {
    final allowed = grants[scope.key]!.control.recipients;
    if (scope.value.entries.any((e) => allowed[e.key] != e.value)) {
      throw const FormatException('channel recipient list');
    }
  }
}

Map<String, SpaceChannel> _visibleProtected(
  GroupState state,
  NodeId viewer,
  Map<(String, int), _ChannelGrant> grants,
) {
  final visible = <String, SpaceChannel>{};
  for (final scope in state.protectedChannels.values) {
    final id = scope.channelId.hex;
    final current = grants[(id, scope.channelEpoch)]?.control;
    if (current == null ||
        current.channel.archived ||
        current.channel.kind != SpaceChannelKind.text ||
        !SpaceAcl(
          state,
        ).allows(viewer, SpacePermission.view, channelId: scope.channelId) ||
        current.recipients.any((id) => !state.isMember(id)) ||
        state.members.values.any(
          (m) =>
              m.role.rank >= GroupRole.admin.rank &&
              !current.recipients.contains(m.nodeId),
        )) {
      continue;
    }
    visible[id] = current.channel;
  }
  return visible;
}
