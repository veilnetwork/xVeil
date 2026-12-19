part of 'space_policy.dart';

// verified() checked every signature. Resolve exactly the signed heads
// observed by the author, including concurrent member checkpoints.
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
  final heads = {for (final h in cut.heads) h.author.hex: h};
  final prefix = entries
      .where((e) => e.seq <= (heads[e.author.hex]?.seq ?? -1))
      .toList();
  for (final h in cut.heads) {
    final last = prefix.singleWhere(
      (e) => e.author == h.author && e.seq == h.seq,
    );
    if (controlEntryHash(last) != h.hash) throw const FormatException('head');
  }
  final prev = heads[entry.author.hex];
  if (entry.seq != (prev?.seq ?? -1) + 1 ||
      entry.prevHash != (prev?.hash ?? '')) {
    throw const FormatException('predecessor');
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
  final visible = <String, SpacePost>{};
  final originals = <String, int>{};
  final previous = <String, String>{};
  final sequence = <String, int>{};
  final order = List.generate(rows.length, (i) => i)
    ..sort((i, j) => (rows[i]['seq'] as int).compareTo(rows[j]['seq']));
  for (final i in order) {
    final post = SpacePost.fromJson(rows[i])!;
    final author = post.author.hex;
    final pk = post.authorPubKey.toJS;
    final payload = post.canonicalBytes().toJS;
    final sig = post.signature.toJS;
    if (post.spaceId != manifest.groupId ||
        !post.isCheckpointed ||
        post.isLifecycleScoped ||
        !post.isStructurallyValid ||
        post.seq != (sequence[author] ?? 0) ||
        post.prevHash != (previous[author] ?? '') ||
        !(post.author == manifest.owner
                ? verify(pk, payload, sig)
                : verifyMember(author.toJS, pk, payload, sig))
            .toDart) {
      throw const FormatException('publication');
    }
    sequence[author] = post.seq + 1;
    previous[author] = digest.sha256.convert([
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
    // Supported changes to membership are removals and bans. A later
    // grant must not validate a publication from an earlier membership.
    final checkpoint = entries.singleWhere((e) => controlEntryHash(e) == hash);
    final ownerHead = checkpoint.controlCheckpoint!.heads
        .where((h) => h.author == manifest.owner)
        .firstOrNull;
    if (!removal &&
        entries.any(
          (e) =>
              e.author == manifest.owner &&
              e.seq > (ownerHead?.seq ?? -1) &&
              e.target == post.author &&
              (e.op == ControlOp.removeMember || e.op == ControlOp.ban),
        )) {
      throw const FormatException('revoked grant');
    }
    final content = await _openPost(post, key);
    final target = '$author:${post.targetSeq ?? post.seq}';
    if (!post.isMutation) originals[target] = i;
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
        author: item.value.author,
        seq: item.value.targetSeq ?? item.value.seq,
        atMs: moderationTime,
      ))
        {
          'id': item.key,
          'author': item.value.author.hex,
          if (item.value.author == viewer &&
              item.value.type == SpacePostType.post &&
              item.value.media.isEmpty &&
              base64Encode(item.value.authorPubKey) == bundle['pk'])
            'revision': item.value.seq,
          'owner': item.value.author == manifest.owner,
          if (item.value.visibility == SpacePostVisibility.public &&
              manifest.visibility == SpaceVisibility.public)
            'public': true,
          'title': item.value.title,
          'body': item.value.body,
          'edited': item.value.isMutation,
          'ts': spacePostOrderAt(
            SpacePost.fromJson(rows[originals[item.key]!])!.publishedAtMs,
            received[originals[item.key]!],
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

@JS('xveilSignPost')
external JSUint8Array signPost(JSUint8Array bytes);

Future<Map<String, dynamic>> _publish(
  Map bundle,
  SpaceManifest manifest,
  List<ControlEntry> entries,
  GroupState state,
  NodeId viewer,
  Uint8List key,
) async {
  final draft = bundle['draft'] as Map;
  final operation = SpacePostOperation.fromName(draft['operation'] as String)!;
  final mutation = operation != SpacePostOperation.publish;
  final deleting = operation == SpacePostOperation.delete;
  final targetSeq = mutation
      ? int.parse((draft['target'] as String).split(':').last)
      : null;
  final cleartext = SpacePostCleartext(
    isTombstone: deleting,
    title: (draft['title'] as String).trim(),
    body: (draft['body'] as String).trim(),
  );
  if (!cleartext.isStructurallyValid ||
      (!deleting && cleartext.body.isEmpty) ||
      utf8.encode(cleartext.body).length > 4096 ||
      utf8.encode(cleartext.title).length > 256) {
    throw const FormatException('draft');
  }
  final pk = base64Decode(bundle['pk']);
  final created = DateTime.now().millisecondsSinceEpoch;
  final published = created;
  final spaceId = manifest.groupId;
  const type = SpacePostType.post;
  final accepted = foldControlLog(
    owner: manifest.owner,
    entries: entries,
    initialName: manifest.name,
    verify: (_) => true,
  ).accepted;
  if (accepted.length != entries.length) throw const FormatException('control');
  final heads = <String, SpaceControlHead>{};
  for (final e in accepted) {
    if (e.seq > (heads[e.author.hex]?.seq ?? -1)) {
      heads[e.author.hex] = SpaceControlHead(
        author: e.author,
        seq: e.seq,
        hash: controlEntryHash(e),
      );
    }
  }
  final mine = heads[viewer.hex];
  final checkpoint = ControlEntry(
    version: 4,
    groupId: spaceId,
    author: viewer,
    seq: (mine?.seq ?? -1) + 1,
    prevHash: mine?.hash ?? '',
    seen: accepted.isEmpty
        ? null
        : '${accepted.last.author.hex}:${accepted.last.seq}',
    op: ControlOp.checkpoint,
    target: null,
    role: null,
    controlCheckpoint: SpaceControlCheckpoint(
      heads.values.toList()
        ..sort((a, b) => a.author.hex.compareTo(b.author.hex)),
    ),
    policyVersion: state.policyVersion,
    createdAtMs: created,
    signature: Uint8List(0),
  );
  final control = checkpoint.withSignature(
    signPost(checkpoint.canonicalBytes().toJS).toDart,
    pk,
  );
  final checkpointHash = controlEntryHash(control);
  var seq = 0;
  var prevHash = '';
  for (final row in bundle['p'] ?? const []) {
    final previous = SpacePost.fromJson(row)!;
    if (previous.author != viewer || previous.seq < seq) continue;
    seq = previous.seq + 1;
    prevHash = digest.sha256.convert([
      ...previous.canonicalBytes(),
      ...previous.signature,
    ]).toString();
  }
  final isPublic = manifest.visibility == SpaceVisibility.public;
  late final SpacePost unsigned;
  if (isPublic) {
    unsigned = SpacePost(
      spaceId: spaceId,
      author: viewer,
      seq: seq,
      prevHash: prevHash,
      type: type,
      visibility: SpacePostVisibility.public,
      title: cleartext.title,
      body: cleartext.body,
      media: cleartext.media,
      policyVersion: state.policyVersion,
      createdAtMs: created,
      publishedAtMs: published,
      version: mutation ? 7 : 5,
      operation: operation,
      targetSeq: targetSeq,
      controlCheckpointHash: checkpointHash,
      signature: Uint8List(0),
    );
  } else {
    final encoded = cleartext.encode();
    try {
      final encrypted = await encryptSpacePostPayload(
        spaceId: spaceId,
        membershipEpoch: state.epoch,
        author: viewer,
        seq: seq,
        prevHash: prevHash,
        postType: type.name,
        visibility: SpacePostVisibility.members.name,
        policyVersion: state.policyVersion,
        createdAtMs: created,
        publishedAtMs: published,
        controlCheckpointHash: checkpointHash,
        postOperation: mutation ? operation.name : '',
        targetSeq: targetSeq,
        clearText: encoded,
        epochKey: key,
      );
      unsigned = SpacePost(
        spaceId: spaceId,
        author: viewer,
        seq: seq,
        prevHash: prevHash,
        type: type,
        visibility: SpacePostVisibility.members,
        title: '',
        body: '',
        policyVersion: state.policyVersion,
        createdAtMs: created,
        publishedAtMs: published,
        version: mutation ? 8 : 6,
        operation: operation,
        targetSeq: targetSeq,
        membershipEpoch: state.epoch,
        encryptedPayload: encrypted,
        controlCheckpointHash: checkpointHash,
        signature: Uint8List(0),
      );
    } finally {
      encoded.fillRange(0, encoded.length, 0);
    }
  }

  final post = unsigned.withSignature(
    signPost(unsigned.canonicalBytes().toJS).toDart,
    pk,
  );
  return {'postControl': control.toJson(), 'postRow': post.toJson()};
}

List<Map<String, dynamic>> _discussion(
  List<GroupMessage> rows,
  NodeId viewer,
  String? pk,
  List<SpacePublicComment> projections,
) {
  rows.sort((a, b) {
    final t = a.createdAtMs.compareTo(b.createdAtMs);
    return t != 0 ? t : a.ref.compareTo(b.ref);
  });
  return [
    for (final item in projectSpacePostComments(rows))
      {
        'id': item.ref,
        if (projections.any(
          (pc) =>
              pc.postId == item.root.spacePostId &&
              pc.ref == item.ref &&
              pc.seq == (item.revision ?? item.root).seq &&
              base64Encode(pc.authorPubKey) ==
                  base64Encode((item.revision ?? item.root).authorPubKey),
        ))
          'public': true,
        'author': item.author.hex,
        'mine': item.author == viewer,
        if (item.author == viewer &&
            base64Encode(item.root.authorPubKey) == pk &&
            base64Encode((item.revision ?? item.root).authorPubKey) == pk)
          'revision': (item.revision ?? item.root).seq,
        'edited': item.edited,
        'body': item.body,
        'replyTo': ?item.replyTo,
        if (item.attachment case final media?)
          'attachment': {
            'reference': true,
            'name': media.name ?? 'attachment.bin',
            'cid': media.contentId,
          },
      },
  ];
}
