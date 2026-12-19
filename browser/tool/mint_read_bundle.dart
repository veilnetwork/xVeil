// Mint a reading bundle with the SHIPPED constructors, so structural validity is
// guaranteed by construction rather than by guessing the version gates.
//
// The earlier attempt wrote the JSON by hand and was refused even at baseline; this
// builds ControlEntry / SpaceManifest / SpaceChannel objects and takes toJson(), the
// same path group_service.dart:10020-10090 uses.
//
// Emits {m, c, ke, me, open} on stdout. `open` is the epoch key payload the reader's
// open(blob) callback returns.
//
// ignore_for_file: avoid_relative_lib_imports
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/dart.dart';

import '../../lib/core/ids.dart';
import '../../lib/crypto/blake3.dart';
import '../../lib/domain/group.dart';
import '../../lib/domain/device_sync.dart';
import '../../lib/domain/group_epoch.dart';
import '../../lib/domain/group_message.dart';
import '../../lib/domain/group_reaction.dart';
import '../../lib/domain/group_payload.dart';
import '../../lib/domain/space_channel.dart';
import '../../lib/domain/space_moderation.dart';

NodeId id(int byte) => NodeId.fromHex(
  List.filled(32, byte).map((v) => v.toRadixString(16).padLeft(2, '0')).join(),
);

Future<void> main(List<String> args) async {
  final extraOp = args.isEmpty ? 'setRole' : args.first;
  final seed = Uint8List.fromList(List.filled(32, 7));
  final algo = DartEd25519();
  final pair = await algo.newKeyPairFromSeed(seed);
  final pub = Uint8List.fromList((await pair.extractPublicKey()).bytes);
  Future<Uint8List> sigOf(List<int> b) async =>
      Uint8List.fromList((await algo.sign(b, keyPair: pair)).bytes);

  final devices = extraOp == 'devices';
  final owner = devices ? NodeId(blake3Hash(pub)) : id(1);
  final gid = id(extraOp == "second" ? 5 : 2);
  // args: [extraOp, readerHex, referenceCid]. The reader defaults to a synthetic id
  // for the older cases; a scoped content request needs the real BLAKE3(pub) identity.
  final me = args.length > 1 && args[1].length == 64
      ? NodeId.fromHex(args[1])
      : id(3);
  final refCid = args.length > 2 && args[2].length == 64 ? args[2] : '0a' * 32;
  const createdAtMs = 1700000000000;
  final key = Uint8List.fromList(List.generate(32, (i) => i));

  final unsigned = devices ? SpaceManifest(
    version: SpaceManifest.sovereignDeviceVersion,
    kind: SpaceManifest.sovereignDeviceKind,
    signatureAlgorithm: 'ed25519',
    name: ' xveil.devices',
    groupId: gid,
    owner: owner,
    genesisPubKey: pub,
    createdAtMs: createdAtMs,
  ) : SpaceManifest.space(
    spaceId: gid,
    owner: owner,
    genesisPubKey: pub,
    name: 'Community',
    createdAtMs: createdAtMs,
    visibility: SpaceVisibility.private,
  );
  final manifest = unsigned.withSignature(await sigOf(unsigned.canonicalBytes()));
  if (!devices && !manifest.isSpace) {
    stderr.writeln('manifest not a valid space');
    exit(2);
  }

  final channel = SpaceChannel(
    spaceId: gid,
    channelId: defaultSpaceChannelId(gid),
    kind: SpaceChannelKind.text,
    name: 'general',
    description: '',
    position: 0,
    isDefault: true,
    archived: false,
    history: SpaceChannelHistory.fromJoin,
    createdBy: owner,
    createdAtMs: createdAtMs,
  );

  final commitment = groupEpochKeyCommitment(groupId: gid, epoch: 1, key: key);
  final size = switch (extraOp) {
    'restrictedSubset' => 3,
    'legacyFullGroup' => 32,
    'expandedGroup' => 33,
    'fullGroup' => 64,
    'overGroup' => 65,
    _ => 2,
  };
  final others = [for (var i = 2; i < size; i++) id(i + 2)];
  final sealSet = buildGroupEpochSealSet(
    groupId: gid,
    epoch: 1,
    keyCommitment: commitment,
    // Seal to every member, as the native producer does: a set that omits a member
    // is not a rotation the fold will accept.
    entries: [
      (recipient: owner, sealed: Uint8List.fromList([8, 8, 8])),
      for (final other in others)
        (recipient: other, sealed: Uint8List.fromList([7, 7, 7])),
      (recipient: me, sealed: Uint8List.fromList([9, 9, 9])),
    ],
  );

  final entries = <ControlEntry>[];
  Future<void> push(
    ControlOp op, {
    NodeId? target,
    GroupRole? role,
    SpaceChannel? ch,
    SpaceChannelControlEnvelope? opaque,
    GroupEpochDescriptor? ek,
    SpaceModerationAction? action,
  }) async {
    final prev = entries.isEmpty ? '' : controlEntryHash(entries.last);
    final unsignedRow = ControlEntry(
      version: opaque != null ? 5 : action == null ? 2 : 8,
      moderationAction: action,
      groupId: gid,
      author: owner,
      seq: entries.length,
      prevHash: prev,
      op: op,
      target: target,
      role: role,
      policyVersion: 0,
      createdAtMs: action?.createdAtMs ?? createdAtMs + entries.length,
      signature: Uint8List(0),
      channel: ch,
      channelControl: opaque,
      epochDescriptor: ek,
    );
    if (!unsignedRow.isStructurallyValid) {
      stderr.writeln('row ${op.name} not structurally valid');
      exit(3);
    }
    entries.add(
      ControlEntry(
        version: opaque != null ? 5 : action == null ? 2 : 8,
        moderationAction: action,
        groupId: gid,
        author: owner,
        seq: unsignedRow.seq,
        prevHash: prev,
        op: op,
        target: target,
        role: role,
        policyVersion: 0,
        createdAtMs: unsignedRow.createdAtMs,
        signature: await sigOf(unsignedRow.canonicalBytes()),
        authorPubKey: pub,
        channel: ch,
        channelControl: opaque,
        epochDescriptor: ek,
      ),
    );
  }

  if (devices) {
    await push(ControlOp.addMember, target: me, role: GroupRole.member);
    await push(ControlOp.addMember, target: id(4), role: GroupRole.member);
    await push(ControlOp.removeMember, target: me);
    final writer = await algo.newKeyPairFromSeed(Uint8List(32)..fillRange(0,32,8));
    final writerKey = Uint8List.fromList((await writer.extractPublicKey()).bytes);
    final messages = <GroupMessage>[];
    for (final kind in [DeviceSyncKind.msgMirror, DeviceSyncKind.msgEdit, DeviceSyncKind.msgGone]) {
      final event = DeviceSyncEvent(kind: kind, key:'id', tsMs:createdAtMs + messages.length,
        payload:{'peer':'a'*64, 'dir':'outgoing','body':kind.name});
      final row = GroupMessage(groupId:gid,author:id(4),seq:messages.length,
        prevHash:'',body:event.toBody(),policyVersion:0,createdAtMs:event.tsMs,signature:Uint8List(0));
      final sig = await algo.sign(row.canonicalBytes(),keyPair:writer);
      messages.add(row.withSignature(Uint8List.fromList(sig.bytes),writerKey));
    }
    Future<Map<String, dynamic>> fileRow(
      String? reference, {
      DeviceSyncEvent? cloud,
      int seq = 0,
    }) async {
      final event =
          cloud ??
          DeviceSyncEvent(
            kind: DeviceSyncKind.msgMirror,
            key: 'id',
            tsMs: createdAtMs,
            payload: {
              'peer': 'a' * 64,
              'dir': 'incoming',
              'body': '',
              'cid': 'b' * 64,
              'fname': 'history.bin',
            },
          );
      final row = GroupMessage(
        groupId: gid,
        author: id(4),
        seq: seq,
        prevHash: '',
        body: event.toBody(),
        policyVersion: 0,
        createdAtMs: event.tsMs,
        signature: Uint8List(0),
        attachment: reference == null
            ? null
            : MediaObject(
                kind: cloud == null ? 'file' : 'cloud',
                cid: reference,
                dataB64: 'AA==',
                w: 1,
                h: 1,
              ),
      );
      final sig = await algo.sign(row.canonicalBytes(), keyPair: writer);
      return row
          .withSignature(Uint8List.fromList(sig.bytes), writerKey)
          .toJson();
    }

    final cloud = <Map<String, dynamic>>[];
    for (final (label, rev, parent) in [
      ('a', 1, null),
      ('b', 2, 'a'),
      ('c', 2, 'a'),
      ('d', 3, 'b'),
      ('e', 4, null),
    ]) {
      final event = DeviceSyncEvent(
        kind: DeviceSyncKind.cloudEntry,
        key: 'note',
        tsMs: createdAtMs + cloud.length,
        payload: label == 'e'
            ? {'del': true, 'rev': rev}
            : {
                'type': 'note',
                'name': 'note.txt',
                'size': 12,
                'created': createdAtMs,
                'cid': label * 64,
                'rev': rev,
                if (parent != null) 'parents': [parent * 64],
              },
      );
      cloud.add(
        await fileRow(
          label == 'e'
              ? null
              : label == 'd'
              ? 'a' * 64
              : label * 64,
          cloud: event,
          seq: cloud.length + 5,
        ),
      );
    }
    stdout.writeln(jsonEncode({'m': manifest.toJson(),
      'g':[for(final row in messages)row.toJson()],
      'cloud': cloud,
      'file': await fileRow('b' * 64),
      'missing': await fileRow(null),
      'mismatch': await fileRow('c' * 64),
      'c': [for (final entry in entries) entry.toJson()]}));
    return;
  }
  await push(ControlOp.createChannel, ch: channel);
  await push(ControlOp.addMember, target: me, role: GroupRole.admin);
  for (final other in others) {
    await push(ControlOp.addMember, target: other, role: GroupRole.member);
  }
  final withdrawal = ['removeOther', 'banOther', 'removedViewer'].contains(extraOp);
  if (withdrawal) {
    await push(ControlOp.addMember, target: id(4), role: GroupRole.member);
    await push(
      extraOp == 'banOther' ? ControlOp.ban : ControlOp.removeMember,
      target: id(4),
      ek: sealSet.descriptor,
    );
  } else if (extraOp == 'setRole') {
    await push(ControlOp.setRole, target: me, role: GroupRole.member);
  } else if (extraOp == 'removeMember') {
    await push(ControlOp.removeMember, target: me);
  }
  if (!withdrawal) await push(ControlOp.rotateEpoch, ek: sealSet.descriptor);

  final grants = <Map<String, dynamic>>[];
  final ownerGrants = <Map<String, dynamic>>[];
  final hidden = <Map<String, dynamic>>[];
  final opened = <String>[];
  if (extraOp == 'mixed' || extraOp == 'restrictedSubset') {
    final cid = id(11);
    final secret = SpaceChannel(
      spaceId: gid, channelId: cid, kind: SpaceChannelKind.text,
      name: 'members only', description: '', position: 1, isDefault: false,
      access: SpaceChannelAccess.restricted, archived: false,
      history: SpaceChannelHistory.fromJoin, createdBy: owner,
      createdAtMs: createdAtMs + entries.length,
    );
    final recipients = [owner, me]..sort((a,b) => a.hex.compareTo(b.hex));
    for (final epoch in [1, 2]) {
      final channelKey = Uint8List(32)..fillRange(0, 32, 90 + epoch);
      final hash = groupEpochKeyCommitment(groupId: cid, epoch: epoch, key: channelKey);
      final grant = buildGroupEpochSealSet(
        groupId: cid, epoch: epoch, keyCommitment: hash,
        entries: [for (final recipient in recipients)
          // A complete set across two rotations crosses the old 96 kB cap.
          (recipient: recipient, sealed: Uint8List(18000)..[0] = epoch)],
      );
      grants.add(grant.envelopeFor(me)!.toJson());
      ownerGrants.add(grant.envelopeFor(owner)!.toJson());
      opened.add(base64Encode(encodeGroupEpochKeyPayload(
        groupId: cid, epoch: epoch, key: channelKey,
      )));
      final ts = createdAtMs + 1100 + epoch;
      final payload = await encryptSpaceChannelMessagePayload(
        spaceId: gid, channelId: cid, channelEpoch: epoch, author: owner,
        seq: epoch + 1, prevHash: '', policyVersion: 0, createdAtMs: ts,
        clearText: GroupMessageCleartext(
          body: 'sealed text $epoch',
          attachment: MediaObject(kind: 'file', name: 'sealed.bin',
            mimeType: 'application/octet-stream', contentId: refCid, size: 263144),
        ).encode(),
        channelKey: channelKey,
      );
      GroupMessage row(Uint8List sig) => GroupMessage(
        groupId: gid, author: owner, seq: epoch + 1, prevHash: '', body: '',
        policyVersion: 0, createdAtMs: ts, signature: sig, version: 3,
        channelEpoch: epoch, channelId: cid, encryptedPayload: payload,
        authorPubKey: pub,
      );
      hidden.add(row(await sigOf(row(Uint8List(0)).canonicalBytes())).toJson());
      final encrypted = await encryptSpaceChannelControlPayload(
        spaceId: gid, channelId: cid, channelEpoch: epoch, keyCommitment: hash,
        author: owner, policyVersion: 0, createdAtMs: createdAtMs + entries.length,
        channelKey: channelKey, clearText: SpaceChannelControlCleartext(
          channel: secret.copyWith(name: 'members only $epoch'), recipients: recipients,
        ).encode(),
      );
      await push(epoch == 1 ? ControlOp.createChannel : ControlOp.updateChannel,
        opaque: SpaceChannelControlEnvelope(
          spaceId: gid, channelId: cid, channelEpoch: epoch,
          keyDescriptor: grant.descriptor, encryptedControl: encrypted,
        ),
      );
    }
  }
  if (extraOp == 'channels') {
    final second = SpaceChannel(
      spaceId: gid, channelId: id(11), kind: SpaceChannelKind.text,
      name: 'other', description: '', position: 1, isDefault: true,
      archived: false, history: SpaceChannelHistory.fromJoin,
      createdBy: owner, createdAtMs: createdAtMs + entries.length,
    );
    await push(ControlOp.createChannel, ch: second);
    final renamed = channel.copyWith(name: 'renamed', isDefault: false);
    await push(ControlOp.updateChannel, ch: renamed);
    await push(ControlOp.updateChannel, ch: renamed.copyWith(
      history: SpaceChannelHistory.since, historySinceMs: createdAtMs + 1001,
    ));
    await push(ControlOp.updateChannel, ch: renamed.copyWith(archived: true));
    await push(ControlOp.updateChannel, ch: renamed);
  }
  if (extraOp == 'laterRole') {
    await push(ControlOp.setRole, target: me, role: GroupRole.member);
  }

  // Owner-authored channel rows under the FINAL epoch this log establishes, chained
  // per author and signed over canonicalBytes. Minted with the shipped constructors so
  // the reader's own checks hold by construction rather than by guesswork.
  final author = extraOp == 'moderated' ? me : owner;
  Future<List<Map<String, dynamic>>> rowsFor(List<GroupMessageCleartext> clears) async {
    final out = <Map<String, dynamic>>[];
    var prev = '';
    for (var i = 0; i < clears.length; i++) {
      final ts = createdAtMs + (extraOp == 'laterRole' ? 2 : 1000) + i;
      final enc = await encryptGroupPayload(
        groupId: gid, membershipEpoch: 1, author: author, seq: i, prevHash: prev,
        policyVersion: 0, createdAtMs: ts, clearText: clears[i].encode(), epochKey: key,
      );
      GroupMessage row(Uint8List sig) => GroupMessage(
        groupId: gid, author: author, seq: i, prevHash: prev, body: '',
        policyVersion: 0, createdAtMs: ts, signature: sig, version: 2,
        membershipEpoch: 1, channelId: channel.channelId, encryptedPayload: enc,
        authorPubKey: pub,
      );
      final signedRow = row(await sigOf(row(Uint8List(0)).canonicalBytes()));
      out.add(signedRow.toJson());
      prev = groupMessageHash(signedRow);
    }
    return out;
  }

  final messageRows = await rowsFor([
    GroupMessageCleartext(body: 'Простое'),
    GroupMessageCleartext(
      body: 'Со ссылкой',
      attachment: MediaObject(
        kind: 'file', name: 'ref.bin', mimeType: 'application/octet-stream',
        size: 4, contentId: refCid,
      ),
    ),
  ]);

  final reactions = <Map<String, dynamic>>[];
  final many = extraOp == 'manyReactions';
  final wrongScope = extraOp == 'mixed';
  if (extraOp == 'reactions' || many || wrongScope) {
    final choices = wrongScope ? ['🔥'] : many ? [...List.filled(150, '🔥'), '', '👍'] : ['👍', '🔥', ''];
    for (final emoji in choices) {
      final seq = reactions.length;
      final ts = createdAtMs + 2000 + (many && seq == 151 ? 1 : seq);
      final payload = await encryptGroupReactionPayload(
        groupId: gid, membershipEpoch: 1, author: author, seq: seq,
        createdAtMs: ts, epochKey: key, reactionVersion: 4,
        clearText: GroupReactionCleartext(
          target: '${author.hex}:${wrongScope ? 2 : 0}', emoji: emoji, schemaVersion: 2,
        ).encode(),
      );
      GroupReaction row(Uint8List signature) => GroupReaction(
        groupId: gid, author: author, seq: seq, target: '', emoji: '',
        createdAtMs: ts, signature: signature, authorPubKey: pub, version: 4,
        membershipEpoch: 1, encryptedPayload: payload,
      );
      reactions.add(row(await sigOf(row(Uint8List(0)).canonicalBytes())).toJson());
    }
  }
  if (extraOp == 'moderated') {
    await push(ControlOp.moderate, target: me, action: SpaceModerationAction(
      kind: SpaceModerationKind.deleteMessage,
      target: me,
      scope: SpaceModerationScope.channel,
      reason: 'test',
      createdAtMs: createdAtMs + 2000,
      channelId: channel.channelId,
      reference: SpaceModerationReference(
        kind: SpaceModerationReferenceKind.message,
        author: me,
        seq: 0,
        channelId: channel.channelId,
      ),
    ));
  }
  final before = entries.toList();
  if (extraOp == 'withRemoval') {
    final revoked = buildGroupEpochSealSet(
      groupId: gid,
      epoch: 2,
      keyCommitment: groupEpochKeyCommitment(groupId: gid, epoch: 2, key: Uint8List(32)),
      entries: [(recipient: owner, sealed: Uint8List.fromList([7, 7, 7]))],
    );
    await push(ControlOp.removeMember, target: me, ek: revoked.descriptor);
  }
  stdout.writeln(
    jsonEncode({
      'g': messageRows,
      if (grants.isNotEmpty) 'cke': grants,
      if (ownerGrants.isNotEmpty) 'ownerGrants': ownerGrants,
      if (hidden.isNotEmpty) 'hidden': hidden,
      if (opened.isNotEmpty) 'opened': opened,
      if (reactions.isNotEmpty) 'r': reactions,
      'm': manifest.toJson(),
      'c': [for (final e in before) e.toJson()],
      if (extraOp == 'withRemoval') 'removed': [for (final e in entries) e.toJson()],
      'ke': sealSet.envelopeFor(me)!.toJson(),
      if (others.isNotEmpty) 'otherKe': sealSet.envelopeFor(others.first)!.toJson(),
      'me': extraOp == 'removedViewer' ? id(4).hex : me.hex,
      'open': base64.encode(
        encodeGroupEpochKeyPayload(groupId: gid, epoch: 1, key: key),
      ),
    }),
  );
}
