part of 'space_policy.dart';

@JS('xveilSignPublicComment')
external JSUint8Array _signPublicComment(JSUint8Array bytes);

String _publicGeneration(NodeId id) => digest.sha256
    .convert(utf8.encode('xveil.space-post-lifecycle.genesis.v1|${id.hex}'))
    .toString();

// Only the separately signed public projection marks a comment public.
// The encrypted counterpart has already passed membership and device checks.
List<SpacePublicComment> _publicComments(
  Map bundle,
  SpaceManifest manifest,
  Map<String, List<GroupMessage>> comments,
  List<GroupMessage> moderated,
) {
  final raw = bundle['pc'] as List? ?? const [];
  if (raw.isEmpty) return [];
  if (raw.length > 32 || manifest.visibility != SpaceVisibility.public) {
    throw const FormatException();
  }
  // The feed verifies the signatures and grants of this same set before
  // returning a preview. Include tombstoned roots for retained history.
  final publicPosts = (bundle['p'] as List)
      .map((row) => SpacePost.fromJson(row)!)
      .where((p) => !p.isMutation && p.visibility == SpacePostVisibility.public)
      .map((p) => p.postId)
      .toSet();
  final rows = <SpacePublicComment>[];
  for (final value in raw) {
    final pc = SpacePublicComment.fromJson(value)!;
    if (!publicPosts.contains(pc.postId)) throw const FormatException();
    final msg =
        [
          ...?comments[pc.postId],
          ...moderated.where((m) => m.spacePostId == pc.postId),
        ].singleWhere(
          (m) =>
              m.author == pc.author &&
              m.seq == pc.seq &&
              base64Encode(m.authorPubKey) == base64Encode(pc.authorPubKey),
        );
    final op = msg.deleteOf != null
        ? SpacePublicCommentOperation.delete
        : msg.editOf != null
        ? SpacePublicCommentOperation.edit
        : SpacePublicCommentOperation.create;
    if (pc.spaceId != manifest.groupId ||
        pc.lifecycleGeneration != _publicGeneration(manifest.groupId) ||
        !pc.isStructurallyValid ||
        pc.createdAtMs != msg.createdAtMs ||
        // Authenticate a moderated predecessor without decrypting its body.
        // It participates only in the hash chain, never in the discussion.
        (!moderated.contains(msg) &&
            (pc.operation != op ||
                pc.replyTo != msg.replyTo ||
                pc.body != msg.body ||
                jsonEncode(pc.media?.toJson()) !=
                    jsonEncode(msg.attachment?.toJson()) ||
                (op != SpacePublicCommentOperation.create &&
                    pc.ref != (msg.editOf ?? msg.deleteOf)))) ||
        !_verifyProjection(
          pc.authorPubKey.toJS,
          pc.canonicalBytes().toJS,
          pc.signature.toJS,
        ).toDart) {
      throw const FormatException();
    }
    rows.add(pc);
  }
  rows.sort((a, b) => a.seq.compareTo(b.seq));
  final heads = <String, SpacePublicComment>{};
  for (final pc in rows) {
    final chain = '${pc.postId}/${pc.author.hex}';
    final last = heads[chain];
    if (pc.prevHash != (last?.recordHash ?? '') ||
        pc.seq <= (last?.seq ?? -1) ||
        (pc.targetSeq != null &&
            !rows.any(
              (r) =>
                  r.postId == pc.postId &&
                  r.author == pc.author &&
                  r.seq == pc.targetSeq &&
                  r.operation == SpacePublicCommentOperation.create,
            ))) {
      throw const FormatException();
    }
    heads[chain] = pc;
  }
  return rows;
}

@JS('xveilVerifyProjection')
external JSBoolean _verifyProjection(
  JSUint8Array key,
  JSUint8Array message,
  JSUint8Array signature,
);

Map _signProjection(
  GroupMessage row,
  String text,
  String? action,
  String? target,
  List<SpacePublicComment> prior,
) {
  final op = switch (action) {
    'edit' => SpacePublicCommentOperation.edit,
    'delete' => SpacePublicCommentOperation.delete,
    _ => SpacePublicCommentOperation.create,
  };
  final head = prior
      .where((e) => e.postId == row.spacePostId && e.author == row.author)
      .lastOrNull;
  final unsigned = SpacePublicComment(
    spaceId: row.groupId,
    postId: row.spacePostId!,
    author: row.author,
    seq: row.seq,
    prevHash: head?.recordHash ?? '',
    operation: op,
    targetSeq: op == SpacePublicCommentOperation.create
        ? null
        : int.parse(target!.split(':').last),
    body: text,
    replyTo: action == 'reply' ? target : null,
    lifecycleGeneration: _publicGeneration(row.groupId),
    createdAtMs: row.createdAtMs,
    signature: Uint8List(0),
    authorPubKey: Uint8List(0),
  );
  return unsigned
      .withSignature(
        _signPublicComment(unsigned.canonicalBytes().toJS).toDart,
        row.authorPubKey,
      )
      .toJson();
}
