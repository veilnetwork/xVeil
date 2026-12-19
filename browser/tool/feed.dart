part of 'space_policy.dart';

// verified() already accepted every control signature and restricts all
// writers to the owner. A checkpoint must describe that exact signed prefix.
GroupState _prefix(
  SpaceManifest manifest,
  List<ControlEntry> entries,
  String hash,
) {
  final entry = entries.singleWhere((e) => controlEntryHash(e) == hash);
  final cut = entry.controlCheckpoint;
  if (entry.op != ControlOp.checkpoint ||
      cut == null ||
      !cut.isStructurallyValid) {
    throw const FormatException('checkpoint');
  }
  final prefix = entries.where((e) => e.seq < entry.seq).toList();
  if (entry.seq == 0) {
    if (cut.heads.isNotEmpty || entry.prevHash.isNotEmpty) {
      throw const FormatException();
    }
  } else {
    final head = cut.heads.single;
    if (head.author != manifest.owner ||
        head.seq != entry.seq - 1 ||
        head.hash != entry.prevHash ||
        controlEntryHash(prefix.singleWhere((e) => e.seq == head.seq)) !=
            head.hash) {
      throw const FormatException('predecessor');
    }
  }
  final fold = foldControlLog(
    owner: manifest.owner,
    entries: prefix,
    initialName: manifest.name,
    verify: (_) => true,
  );
  if (fold.accepted.length != prefix.length ||
      fold.state.policyVersion != entry.policyVersion ||
      !fold.state.isMember(entry.author)) {
    throw const FormatException('policy');
  }
  return fold.state;
}

Future<SpacePost> _openPost(SpacePost post, Uint8List key) async {
  if (!post.isEncrypted) return post;
  final epoch = post.membershipEpoch!;
  Uint8List? clear;
  try {
    clear = await decryptSpacePostPayload(
      spaceId: post.spaceId,
      membershipEpoch: epoch,
      author: post.author,
      seq: post.seq,
      prevHash: post.prevHash,
      postType: post.type.name,
      visibility: post.visibility.name,
      policyVersion: post.policyVersion,
      createdAtMs: post.createdAtMs,
      publishedAtMs: post.publishedAtMs,
      controlFrontier: post.controlFrontier?.toJson() ?? const [],
      controlCheckpointHash: post.controlCheckpointHash ?? '',
      postOperation: post.version >= 7 ? post.operation.name : '',
      targetSeq: post.version >= 7 ? post.targetSeq : null,
      lifecycleGeneration: post.lifecycleGeneration ?? '',
      payload: post.encryptedPayload!,
      epochKey: key,
    );
    final decoded = SpacePostCleartext.decode(clear);
    if (decoded == null ||
        decoded.isTombstone != (post.operation == SpacePostOperation.delete)) {
      throw const FormatException('payload');
    }
    return post.withDecryptedContent(decoded);
  } finally {
    clear?.fillRange(0, clear.length, 0);
  }
}

Future<List<Map<String, dynamic>>> _feed(
  Map bundle,
  SpaceManifest manifest,
  List<ControlEntry> entries,
  GroupState state,
  NodeId viewer,
  Uint8List key,
  int moderationTime,
) async {
  final received = bundle['received'] as List;
  final rows = bundle['p'] as List;
  if (rows.length > 32 ||
      rows.length != received.length ||
      !SpaceAcl(state).allows(viewer, SpacePermission.view)) {
    throw const FormatException();
  }
  final cuts = <String, GroupState>{};
  final visible = <int, SpacePost>{};
  var previous = '';
  for (var i = 0; i < rows.length; i++) {
    final post = SpacePost.fromJson(rows[i])!;
    if (post.author != manifest.owner ||
        post.spaceId != manifest.groupId ||
        !post.isCheckpointed ||
        post.isLifecycleScoped ||
        !post.isStructurallyValid ||
        post.seq != i ||
        post.prevHash != previous ||
        !verify(
          post.authorPubKey.toJS,
          post.canonicalBytes().toJS,
          post.signature.toJS,
        ).toDart) {
      throw const FormatException('publication');
    }
    previous = digest.sha256.convert([
      ...post.canonicalBytes(),
      ...post.signature,
    ]).toString();
    final hash = post.controlCheckpointHash!;
    final historical = cuts.putIfAbsent(
      hash,
      () => _prefix(manifest, entries, hash),
    );
    final acl = SpaceAcl(historical);
    final removal = post.operation == SpacePostOperation.delete;
    if (historical.policyVersion != post.policyVersion ||
        !historical.isMember(viewer) ||
        !acl.allows(viewer, SpacePermission.view) ||
        !acl.allows(
          post.author,
          removal ? SpacePermission.view : SpacePermission.publishPosts,
          atMs: post.createdAtMs,
        ) ||
        (post.isEncrypted
            ? post.membershipEpoch != historical.epoch ||
                  historical.epoch != state.epoch
            : manifest.visibility != SpaceVisibility.public)) {
      throw const FormatException('grant');
    }
    final content = await _openPost(post, key);
    final target = post.targetSeq ?? i;
    if (post.isMutation && visible[target]?.visibility != post.visibility) {
      throw const FormatException('target');
    }
    if (removal) {
      visible.remove(target);
    } else {
      visible[target] = content;
    }
  }
  return [
    for (final item in visible.entries)
      if (!state.isModeratedContentRemoved(
        kind: SpaceModerationReferenceKind.spacePost,
        author: manifest.owner,
        seq: item.key,
        atMs: moderationTime,
      ))
        {
          'id': '${manifest.owner.hex}:${item.key}',
          'title': item.value.title,
          'body': item.value.body,
          'edited': item.key != item.value.seq,
          'ts': spacePostOrderAt(
            SpacePost.fromJson(rows[item.key])!.publishedAtMs,
            received[item.key],
          ),
          'media': [
            for (final media in item.value.media)
              if (media.contentId != null)
                {
                  'reference': true,
                  'cid': media.contentId,
                  'name': media.name ?? media.kind,
                },
          ],
        },
  ];
}
