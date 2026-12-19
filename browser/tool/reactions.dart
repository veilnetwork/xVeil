part of 'space_policy.dart';

// GroupReaction signs ciphertext. Only the authenticated, decrypted target
// tells us which namespace to fold, and removal rows must survive reload.
Future<List<int>> _readReactions(
  List rows,
  SpaceManifest manifest,
  GroupState state,
  Uint8List key,
  NodeId recipient,
  String? device,
  int epochStart,
  List<Map<String, dynamic>> messages,
  List<Map<String, dynamic>> posts,
) async {
  if (rows.length > 384) throw const FormatException('reaction limit');
  final acl = SpaceAcl(state);
  final slots = <String>{};
  final checked = <GroupReaction>[];
  for (final row in rows) {
    final r = GroupReaction.fromJson(row)!;
    final pk = r.authorPubKey.toJS;
    final data = r.canonicalBytes().toJS;
    final sig = r.signature.toJS;
    if (!r.isStructurallyValid ||
        !r.isMembershipEncrypted ||
        r.lifecycleGeneration != null ||
        r.groupId != manifest.groupId ||
        r.membershipEpoch != state.epoch ||
        r.createdAtMs < epochStart ||
        !slots.add('${r.author.hex}:${r.seq}') ||
        !state.isMember(r.author) ||
        !acl.allows(
          r.author,
          SpacePermission.publishMessages,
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
    final clear = await decryptGroupReactionPayload(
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
      if (value.schemaVersion != (r.version == 2 ? 1 : 2) ||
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
    final folded = foldReactionsByKind(checked, (_) => true, kind);
    for (final item in visible) {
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
  final latest = <(String, ReactionTargetKind, String), int>{};
  final heads = <String, int>{};
  for (final (i, row) in checked.indexed) {
    final author = row.author.hex;
    final slot = (author, row.targetKind, row.target);
    final previous = latest[slot];
    if (previous == null || isNewerGroupReaction(row, checked[previous])) {
      latest[slot] = i;
    }
    final head = heads[author];
    if (head == null || row.seq > checked[head].seq) heads[author] = i;
  }
  return {...latest.values, ...heads.values}.toList()..sort();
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
) async {
  final posts = draft['kind'] == 'spacePost';
  if (!posts && draft['kind'] != 'message') throw const FormatException();
  final target = draft['target'] as String;
  final item = (result[posts ? 'posts' : 'messages'] as List).singleWhere(
    (r) => r['id'] == target,
  );
  final mine = (item['reactions'] as List? ?? const [])
      .where((r) => r['mine'] == true)
      .firstOrNull?['emoji'];
  final emoji = draft['emoji'] as String;
  if (mine != draft['previous'] ||
      (emoji != '' && !validReactionEmoji(emoji)) ||
      (emoji == '' && mine == null)) {
    throw const FormatException('stale reaction');
  }
  var seq = 0;
  final now = DateTime.now().millisecondsSinceEpoch;
  if (now < epochStart) throw const FormatException('epoch');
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
    final payload = await encryptGroupReactionPayload(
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
      membershipEpoch: state.epoch,
      version: 4,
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
    return unsigned.withSignature(signature, pk).toJson();
  } finally {
    clear.fillRange(0, clear.length, 0);
  }
}
