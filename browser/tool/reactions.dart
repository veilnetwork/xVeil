part of 'space_policy.dart';

// GroupReaction signs ciphertext. Only the authenticated, decrypted target
// tells us which namespace to fold, and removal rows must survive reload.
Future<List<int>> _readReactions(
  Map bundle,
  SpaceManifest manifest,
  GroupState state,
  Uint8List key,
  NodeId recipient,
  String? device,
  int epochStart,
  Map<(String, int), _ChannelGrant> grants,
  List<Map<String, dynamic>> messages,
  List<Map<String, dynamic>> posts,
) async {
  final rows = bundle['r'] as List;
  if (rows.length > 384) throw const FormatException('reaction limit');
  final acl = SpaceAcl(state);
  final slots = <String>{};
  final checked = <GroupReaction>[];
  for (final row in rows) {
    final r = GroupReaction.fromJson(row)!;
    final private = r.isChannelEncrypted;
    final grant = private ? grants[(r.channelId!.hex, r.channelEpoch!)] : null;
    final pk = r.authorPubKey.toJS;
    final data = r.canonicalBytes().toJS;
    final sig = r.signature.toJS;
    if (!r.isStructurallyValid ||
        !r.isEncrypted ||
        (private &&
            (grant == null ||
                !grant.control.recipients.contains(r.author) ||
                r.createdAtMs < grant.issued ||
                grant.control.channel.archived)) ||
        r.lifecycleGeneration != null ||
        r.groupId != manifest.groupId ||
        (!private && r.membershipEpoch != state.epoch) ||
        r.createdAtMs < epochStart ||
        !slots.add('${r.author.hex}:${r.seq}') ||
        !state.isMember(r.author) ||
        !acl.allows(
          r.author,
          SpacePermission.publishMessages,
          channelId: r.channelId,
          atMs: r.createdAtMs,
        ) ||
        !(r.author == recipient && base64Encode(r.authorPubKey) == device
                ? verifyOwn(pk, data, sig)
                : r.author == manifest.owner
                ? verify(pk, data, sig)
                : verifyMember(r.author.hex.toJS, pk, data, sig))
            .toDart) {
      throw const FormatException('reaction authority');
    }
    final clear = private
        ? await decryptSpaceChannelReactionPayload(
            spaceId: manifest.groupId,
            channelId: r.channelId!,
            channelEpoch: r.channelEpoch!,
            author: r.author,
            seq: r.seq,
            createdAtMs: r.createdAtMs,
            reactionVersion: r.version,
            lifecycleGeneration: '',
            payload: r.encryptedPayload!,
            channelKey: grant!.key,
          )
        : await decryptGroupReactionPayload(
            groupId: manifest.groupId,
            membershipEpoch: state.epoch,
            author: r.author,
            seq: r.seq,
            createdAtMs: r.createdAtMs,
            reactionVersion: r.version,
            lifecycleGeneration: '',
            payload: r.encryptedPayload!,
            epochKey: key,
          );
    try {
      final value = GroupReactionCleartext.decode(clear)!;
      if ((private && value.targetKind != ReactionTargetKind.message) ||
          value.schemaVersion != (r.version == 2 ? 1 : 2) ||
          !RegExp(r'^[a-f0-9]{64}:[0-9]{1,16}$').hasMatch(value.target) ||
          utf8.encode(value.emoji).length > 64) {
        throw const FormatException('reaction payload');
      }
      checked.add(r.withDecryptedContent(value));
    } finally {
      clear.fillRange(0, clear.length, 0);
    }
  }
  void project(ReactionTargetKind kind, List<Map<String, dynamic>> visible) {
    // A guessed reference in an ordinary reaction cannot affect a
    // restricted message, even when it arrives before the message.
    final scopes = <String?, Map<String, MessageReactions>>{};
    for (final item in visible) {
      final scope = item['protected'] == true
          ? item['channel'] as String
          : null;
      final folded = scopes.putIfAbsent(
        scope,
        () => foldReactionsByKind(
          checked.where((r) => r.channelId?.hex == scope),
          (_) => true,
          kind,
        ),
      );
      final byEmoji = folded[item['id']];
      if (byEmoji == null) continue;
      item['reactions'] = [
        for (final e in byEmoji.entries)
          {
            'emoji': e.key,
            'count': e.value.length,
            'mine': e.value.contains(recipient),
          },
      ];
    }
  }

  project(ReactionTargetKind.message, messages);
  project(ReactionTargetKind.spacePost, posts);

  // The decrypted target never enters the journal. Keep the winning signed
  // row even for removals, plus the sequence head if the clock moved back.
  final latest = <(String, String?, ReactionTargetKind, String), int>{};
  final heads = <String, int>{};
  for (final (i, row) in checked.indexed) {
    final author = row.author.hex;
    final slot = (author, row.channelId?.hex, row.targetKind, row.target);
    final previous = latest[slot];
    if (previous == null || isNewerGroupReaction(row, checked[previous])) {
      latest[slot] = i;
    }
    final head = heads[author];
    if (head == null || row.seq > checked[head].seq) heads[author] = i;
  }
  // The public log is a hash chain. Keep every authenticated counterpart,
  // even when a later reaction replaces it in the member view.
  final paired = _checkPublicReactions(
    bundle,
    manifest,
    checked,
    recipient,
    posts,
  );
  return {...paired, ...latest.values, ...heads.values}.toList()..sort();
}

@JS('xveilSignReaction')
external JSUint8Array _signReaction(JSUint8Array bytes);

Future<Map<String, dynamic>> _react(
  Map draft,
  Map bundle,
  Map result,
  SpaceManifest manifest,
  GroupState state,
  Uint8List key,
  NodeId recipient,
  int epochStart,
  Map<(String, int), _ChannelGrant> grants,
  Map<String, List<String>> restrictedTargets,
) async {
  final posts = draft['kind'] == 'spacePost';
  if (!posts && draft['kind'] != 'message') throw const FormatException();
  final target = draft['target'] as String;
  final item = (result[posts ? 'posts' : 'messages'] as List).singleWhere(
    (r) => r['id'] == target,
  );
  final channel = item['protected'] == true
      ? state.protectedChannels[item['channel']]!
      : null;
  final grant = channel == null
      ? null
      : grants[(channel.channelId.hex, channel.channelEpoch)]!;
  if (channel != null) {
    result['targets'] = restrictedTargets[channel.channelId.hex]!;
  }
  final mine = (item['reactions'] as List? ?? const [])
      .where((r) => r['mine'] == true)
      .firstOrNull?['emoji'];
  final emoji = draft['emoji'] as String;
  final active = item['myPublicReaction'] as String?;
  if (mine != draft['previous'] ||
      (emoji != '' && !validReactionEmoji(emoji)) ||
      (emoji == '' && mine == null && active == null)) {
    throw const FormatException('stale reaction');
  }
  final publish = draft['publicReaction'] == true;
  if (publish &&
          (!posts ||
              item['public'] != true ||
              active != draft['previousPublic'] ||
              ((emoji.isEmpty || emoji == mine) && active == null)) ||
      !publish && active != null) {
    throw const FormatException('reaction visibility');
  }
  var seq = 0;
  final now = DateTime.now().millisecondsSinceEpoch;
  if (now < epochStart || (grant != null && now < grant.issued)) {
    throw const FormatException('epoch');
  }
  for (final row in bundle['r'] ?? const []) {
    if (row['author'] == recipient.hex) {
      if (row['ts'] > now) throw const FormatException('reaction clock');
      seq = max(seq, (row['seq'] as int) + 1);
    }
  }
  final clear = GroupReactionCleartext(
    target: target,
    emoji: emoji == mine ? '' : emoji,
    targetKind: posts
        ? ReactionTargetKind.spacePost
        : ReactionTargetKind.message,
    schemaVersion: 2,
  ).encode();
  try {
    final payload = channel != null
        ? await encryptSpaceChannelReactionPayload(
            spaceId: manifest.groupId,
            channelId: channel.channelId,
            channelEpoch: channel.channelEpoch,
            author: recipient,
            seq: seq,
            createdAtMs: now,
            reactionVersion: 7,
            lifecycleGeneration: '',
            clearText: clear,
            channelKey: grant!.key,
          )
        : await encryptGroupReactionPayload(
            groupId: manifest.groupId,
            membershipEpoch: state.epoch,
            author: recipient,
            seq: seq,
            createdAtMs: now,
            reactionVersion: 4,
            clearText: clear,
            epochKey: key,
          );
    final unsigned = GroupReaction(
      groupId: manifest.groupId,
      membershipEpoch: channel == null ? state.epoch : null,
      channelId: channel?.channelId,
      channelEpoch: channel?.channelEpoch,
      version: channel == null ? 4 : 7,
      author: recipient,
      seq: seq,
      target: '',
      emoji: '',
      encryptedPayload: payload,
      createdAtMs: now,
      signature: Uint8List(0),
    );
    final data = unsigned.canonicalBytes();
    final signature = _signReaction(data.toJS).toDart;
    final pk = base64Decode(bundle['pk']);
    if (!verifyOwn(pk.toJS, data.toJS, signature.toJS).toDart) {
      throw const FormatException('reaction signature');
    }
    if (publish) {
      final head = (bundle['pr'] as List? ?? const [])
          .map(SpacePublicReaction.fromJson)
          .whereType<SpacePublicReaction>()
          .where((r) => r.postId == target && r.author == recipient)
          .fold<SpacePublicReaction?>(
            null,
            (a, b) => a == null || b.seq > a.seq ? b : a,
          );
      final projection = SpacePublicReaction(
        spaceId: manifest.groupId,
        postId: target,
        author: recipient,
        seq: seq,
        prevHash: head?.recordHash ?? '',
        emoji: emoji == mine ? '' : emoji,
        lifecycleGeneration: _publicGeneration(manifest.groupId),
        createdAtMs: now,
        signature: Uint8List(0),
        authorPubKey: pk,
      );
      result['publicReactionRow'] = projection
          .withSignature(
            _signPublicReaction(projection.canonicalBytes().toJS).toDart,
            pk,
          )
          .toJson();
    }
    return unsigned.withSignature(signature, pk).toJson();
  } finally {
    clear.fillRange(0, clear.length, 0);
  }
}

@JS('xveilSignPublicReaction')
external JSUint8Array _signPublicReaction(JSUint8Array bytes);

Set<int> _checkPublicReactions(
  Map bundle,
  SpaceManifest manifest,
  List<GroupReaction> checked,
  NodeId recipient,
  List<Map<String, dynamic>> posts,
) {
  final raw = bundle['pr'] as List? ?? const [];
  if (raw.isEmpty) return {};
  if (raw.length > 128 || manifest.visibility != SpaceVisibility.public) {
    throw const FormatException('public reaction limit');
  }
  final publicIds = (bundle['p'] as List)
      .map((row) => SpacePost.fromJson(row)!)
      .where((p) => !p.isMutation && p.visibility == SpacePostVisibility.public)
      .map((p) => p.postId)
      .toSet();
  final paired = <int>{};
  final heads = <(String, NodeId), SpacePublicReaction>{};
  final rows = raw.map((r) => SpacePublicReaction.fromJson(r)!).toList()
    ..sort((a, b) => a.seq.compareTo(b.seq));
  for (final pr in rows) {
    final slot = (pr.postId, pr.author);
    final head = heads[slot];
    final index = checked.indexWhere(
      (r) => r.seq == pr.seq && r.author == pr.author,
    );
    if (index < 0 || !paired.add(index)) {
      throw const FormatException('missing reaction');
    }
    final r = checked[index];
    if (!publicIds.contains(pr.postId) ||
        pr.spaceId != manifest.groupId ||
        pr.lifecycleGeneration != _publicGeneration(manifest.groupId) ||
        pr.prevHash != (head?.recordHash ?? '') ||
        pr.createdAtMs != r.createdAtMs ||
        r.targetKind != ReactionTargetKind.spacePost ||
        r.target != pr.postId ||
        r.emoji != pr.emoji ||
        base64Encode(pr.authorPubKey) != base64Encode(r.authorPubKey) ||
        !_verifyProjection(
          pr.authorPubKey.toJS,
          pr.canonicalBytes().toJS,
          pr.signature.toJS,
        ).toDart) {
      throw const FormatException('public reaction mismatch');
    }
    heads[slot] = pr;
  }
  for (final post in posts) {
    final id = post['id'] as String;
    final mine = heads[(id, recipient)];
    if (mine != null && mine.emoji.isNotEmpty) {
      post['myPublicReaction'] = mine.emoji;
    }
    for (final reaction in post['reactions'] ?? const []) {
      final count = heads.values
          .where((h) => h.postId == id && h.emoji == reaction['emoji'])
          .length;
      if (count > 0) reaction['publicCount'] = count;
    }
  }
  return paired;
}
