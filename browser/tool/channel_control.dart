part of 'space_policy.dart';

@JS('xveilSignChannelControl')
external JSUint8Array _signChannelControl(JSUint8Array bytes);

bool _ordinaryChannel(ControlEntry e) =>
    (e.op == ControlOp.createChannel || e.op == ControlOp.updateChannel) &&
    e.channel?.access == SpaceChannelAccess.space &&
    e.channelControl == null;

Map _channelControl(
  Map draft,
  SpaceManifest manifest,
  GroupState state,
  List<ControlEntry> entries,
  NodeId viewer,
  String pk,
) {
  final now = DateTime.now().millisecondsSinceEpoch;
  final acl = SpaceAcl(state);
  final action = draft['action'] as String;
  final create = action == 'create';
  final SpaceChannel channel;
  if (create) {
    if (draft['id'] != null) throw const FormatException();
    final random = Random.secure();
    channel = SpaceChannel(
      spaceId: manifest.groupId,
      channelId: NodeId(
        Uint8List.fromList(List.generate(32, (_) => random.nextInt(256))),
      ),
      kind: SpaceChannelKind.text,
      name: (draft['name'] as String).trim(),
      description: (draft['description'] as String).trim(),
      position: nextSpaceChannelPosition(state.channels.values),
      isDefault: !state.channels.values.any(
        (c) => c.kind == SpaceChannelKind.text && !c.archived,
      ),
      archived: false,
      history: SpaceChannelHistory.fromJoin,
      createdBy: viewer,
      createdAtMs: now,
    );
  } else {
    final current = state.channels[draft['id']]!;
    if (current.kind != SpaceChannelKind.text ||
        current.access != SpaceChannelAccess.space ||
        (current.archived != (action == 'restore')) ||
        !acl.allows(
          viewer,
          SpacePermission.manageChannels,
          channelId: current.channelId,
          categoryId: current.categoryId,
        )) {
      throw const FormatException('channel access');
    }
    channel = switch (action) {
      'edit' => current.copyWith(
        name: (draft['name'] as String).trim(),
        description: (draft['description'] as String).trim(),
      ),
      'default' when !current.isDefault => current.copyWith(isDefault: true),
      'archive' when !current.isDefault => current.copyWith(archived: true),
      'restore' => current.copyWith(archived: false),
      _ => throw const FormatException('channel action'),
    };
  }
  if (!channel.isValid) throw const FormatException();
  final accepted = foldControlLog(
    owner: manifest.owner,
    entries: entries,
    verify: (_) => true,
    initialName: manifest.name,
  ).accepted;
  final mine = accepted.where((e) => e.author == viewer).lastOrNull;
  final row = ControlEntry(
    version: 2,
    groupId: manifest.groupId,
    author: viewer,
    seq: (mine?.seq ?? -1) + 1,
    prevHash: mine == null ? '' : controlEntryHash(mine),
    seen: '${accepted.last.author.hex}:${accepted.last.seq}',
    op: create ? ControlOp.createChannel : ControlOp.updateChannel,
    target: null,
    role: null,
    channel: channel,
    policyVersion: state.policyVersion,
    createdAtMs: now,
    signature: Uint8List(0),
  );
  // Existing controls were authenticated by verified(). Apply the same
  // native conflict and default-channel rules before signing a proposal.
  final next = foldControlLog(
    owner: manifest.owner,
    entries: [...entries, row],
    verify: (_) => true,
    initialName: manifest.name,
  );
  if (!row.isStructurallyValid ||
      next.accepted.length != entries.length + 1 ||
      jsonEncode(next.state.channels[channel.channelId.hex]?.toJson()) !=
          jsonEncode(channel.toJson())) {
    throw const FormatException('channel mutation');
  }
  return row
      .withSignature(
        _signChannelControl(row.canonicalBytes().toJS).toDart,
        base64Decode(pk),
      )
      .toJson();
}
