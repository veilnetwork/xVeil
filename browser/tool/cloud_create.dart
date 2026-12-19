part of 'space_policy.dart';

@JS('xveilSealDocument')
external JSUint8Array _sealDocument(JSString id, JSUint8Array data);
@JS('xveilKeepDocument')
external JSUint8Array _keepDocument(JSString id, JSUint8Array data);
@JS('xveilSignOwner')
external JSUint8Array _signOwner(JSUint8Array data);

Future<Map<String, dynamic>> _createShared(
  NodeId me,
  NodeId peer,
  Uint8List pk,
  Map request,
) async {
  final kind = CloudDocumentKind.values.byName(request['kind']);
  final role = CloudDocumentRole.values.byName(request['role']);
  if (me == peer ||
      kind == CloudDocumentKind.fileCollection ||
      (role != CloudDocumentRole.editor && role != CloudDocumentRole.viewer)) {
    throw const FormatException();
  }
  final note = kind == CloudDocumentKind.note;
  final random = Random.secure();
  Uint8List randomBytes() =>
      Uint8List.fromList(List.generate(32, (_) => random.nextInt(256)));
  String id() => NodeId(randomBytes()).hex;
  final did = NodeId(randomBytes());
  final now = DateTime.now().millisecondsSinceEpoch;
  final epochKey = randomBytes();
  final initial = randomBytes();
  Uint8List? local;
  Uint8List? clear;
  try {
    final first = _sealEpoch(did, null, 0, initial, [me]);
    final shared = _sealEpoch(did, (b) => local = b, 1, epochKey, [me, peer]);
    final base = CloudDocumentRoot(
      documentId: did,
      owner: me,
      ownerPubKey: pk,
      kind: kind,
      codec: note ? cloudRichTextCodecV1 : cloudCollectionCodec(kind)!,
      epochKeyCommitment: first.keyCommitment,
      epochEnvelopeHash: first.bundleHash,
      controlLogRoot: id(),
      createdAtMs: now,
      signature: Uint8List(64),
    );
    final root = base.withSignature(
      _signOwner(base.canonicalBytes().toJS).toDart,
      pk,
    );
    final grant = CloudDocumentControlEntry(
      documentId: did,
      author: me,
      seq: 0,
      prevControlHash: root.controlLogRoot,
      controlId: id(),
      membershipEpoch: 0,
      nextEpoch: 1,
      op: CloudDocumentControlOp.grant,
      target: peer,
      role: role,
      epochKeyCommitment: shared.keyCommitment,
      epochEnvelopeHash: shared.bundleHash,
      closedEpochFrontier: const {},
      createdAtMs: now,
      authorPubKey: pk,
      signature: Uint8List(64),
    );
    final signed = grant.withSignature(
      _signOwner(grant.canonicalBytes().toJS).toDart,
      pk,
    );
    final op = CloudDocumentOperation(
      documentId: did,
      membershipEpoch: 1,
      author: me,
      seq: 0,
      prevAuthorHash: '',
      operationId: id(),
      parentOperationIds: const [],
      opType: note
          ? cloudRichTextOperationType
          : cloudCollectionOperationType(kind)!,
      payloadHash: '0' * 64,
      createdAtMs: now,
      authorPubKey: pk,
      signature: Uint8List(64),
    );
    clear = note
        ? CloudRichTextEdit.checkpoint(text: '', styles: const []).encode()
        : CloudCollectionEdit.checkpoint(const []).encode();
    final payload = await encryptCloudDocumentPayload(
      operation: op,
      clearText: clear,
      epochKey: epochKey,
    );
    final unsigned = op.withPayloadHash(payload.payloadHash);
    final checkpoint = unsigned.withSignature(
      signRow(unsigned.canonicalBytes().toJS).toDart,
      pk,
    );
    final frame = CloudDocumentFrame(
      kind: CloudDocumentFrameKind.invite,
      root: root,
      controls: [signed],
      operations: [checkpoint],
      envelopes: [first, shared],
      payloads: [payload],
    );
    return {'frame': frame.toJson(), 'local': base64Encode(local!)};
  } finally {
    for (final bytes in [initial, epochKey, clear]) {
      bytes?.fillRange(0, bytes.length, 0);
    }
  }
}

CloudDocumentEpochEnvelopeBundle _sealEpoch(
  NodeId did,
  void Function(Uint8List)? keep,
  int epoch,
  Uint8List key,
  List<NodeId> members,
) {
  final data = encodeCloudDocumentEpochKeyPayload(
    documentId: did,
    epoch: epoch,
    key: key,
  );
  try {
    keep?.call(_keepDocument(did.hex.toJS, data.toJS).toDart);
    members.sort((a, b) => a.hex.compareTo(b.hex));
    return CloudDocumentEpochEnvelopeBundle(
      documentId: did,
      epoch: epoch,
      keyCommitment: cloudDocumentEpochKeyCommitment(
        documentId: did,
        epoch: epoch,
        key: key,
      ),
      envelopes: [
        for (final member in members)
          CloudDocumentRecipientEnvelope(
            recipient: member,
            sealed: _sealDocument(member.hex.toJS, data.toJS).toDart,
          ),
      ],
    );
  } finally {
    data.fillRange(0, data.length, 0);
  }
}

Future<Map<String, dynamic>> _changeAccess(
  CloudDocumentFrame frame,
  NodeId peer,
  Uint8List pk,
  String access,
  Uint8List checkpoint,
) async {
  final role = access == 'revoke'
      ? null
      : CloudDocumentRole.values.byName(access);
  final me = frame.root.owner;
  final did = frame.root.documentId;
  final random = Random.secure();
  Uint8List randomBytes() =>
      Uint8List.fromList(List.generate(32, (_) => random.nextInt(256)));
  String id() => NodeId(randomBytes()).hex;
  final key = randomBytes();
  final now = DateTime.now().millisecondsSinceEpoch;
  final last = frame.controls.last;
  final epoch = last.nextEpoch + 1;
  // A fresh grant starts a new membership interval even for the same peer.
  final regrant = last.op == CloudDocumentControlOp.revoke;
  late Uint8List local;
  try {
    final bundle = _sealEpoch(did, (b) => local = b, epoch, key, [
      me,
      if (role != null) peer,
    ]);
    final heads = <String, CloudDocumentAuthorHead>{};
    for (final op in frame.operations) {
      if ((heads[op.author.hex]?.seq ?? -1) < op.seq) {
        heads[op.author.hex] = CloudDocumentAuthorHead(
          seq: op.seq,
          hash: op.recordHash,
        );
      }
    }
    final unsigned = CloudDocumentControlEntry(
      documentId: did,
      author: me,
      seq: last.seq + 1,
      prevControlHash: last.recordHash,
      controlId: id(),
      membershipEpoch: last.nextEpoch,
      nextEpoch: epoch,
      op: role == null
          ? CloudDocumentControlOp.revoke
          : regrant
          ? CloudDocumentControlOp.grant
          : CloudDocumentControlOp.setRole,
      target: peer,
      role: role,
      epochKeyCommitment: bundle.keyCommitment,
      epochEnvelopeHash: bundle.bundleHash,
      closedEpochFrontier: heads,
      createdAtMs: now,
      authorPubKey: pk,
      signature: Uint8List(64),
    );
    final control = unsigned.withSignature(
      _signOwner(unsigned.canonicalBytes().toJS).toDart,
      pk,
    );
    final parents = frame.operations.map((o) => o.operationId).toSet()
      ..removeAll(frame.operations.expand((o) => o.parentOperationIds));
    final prior = heads[me.hex]!;
    final op = CloudDocumentOperation(
      documentId: did,
      membershipEpoch: epoch,
      author: me,
      seq: prior.seq + 1,
      prevAuthorHash: prior.hash,
      operationId: id(),
      parentOperationIds: parents.toList()..sort(),
      opType: frame.operations.first.opType,
      payloadHash: '0' * 64,
      createdAtMs: now,
      authorPubKey: pk,
      signature: Uint8List(64),
    );
    final payload = await encryptCloudDocumentPayload(
      operation: op,
      clearText: checkpoint,
      epochKey: key,
    );
    final row = op.withPayloadHash(payload.payloadHash);
    final signed = row.withSignature(
      signRow(row.canonicalBytes().toJS).toDart,
      pk,
    );
    final next = CloudDocumentFrame(
      kind: regrant
          ? CloudDocumentFrameKind.invite
          : CloudDocumentFrameKind.snapshot,
      root: frame.root,
      controls: [...frame.controls, control],
      operations: [...frame.operations, signed],
      envelopes: [bundle],
      payloads: [...frame.payloads, payload],
    );
    return {'frame': next.toJson(), 'local': base64Encode(local)};
  } finally {
    key.fillRange(0, key.length, 0);
    checkpoint.fillRange(0, checkpoint.length, 0);
  }
}
