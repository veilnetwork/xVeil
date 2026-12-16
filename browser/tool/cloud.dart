part of 'space_policy.dart';

@JS('xveilCloud')
external set cloud(JSFunction value);

// An authenticated view of a complete owner snapshot. Never materialize partial
// operations or reuse a key after an access change.
Future<JSString> note(JSString input, JSFunction open) async {
  final clear = <String, Uint8List>{};
  CloudDocumentOpenedEpochKey? key;
  Uint8List? bytes;
  final empty = ''.toJS;
  try {
    final data = jsonDecode(input.toDart);
    final me = NodeId.fromHex(data['me']);
    final frame = CloudDocumentFrame.fromJson(data['frame'])!;
    // Do not receipt extensions this client does not understand.
    if (frame.encode() != jsonEncode(data['frame'])) return empty;
    final root = frame.root;
    if (root.owner.hex != data['peer'] ||
        root.owner == me ||
        root.kind != CloudDocumentKind.note ||
        root.codec != cloudRichTextCodecV1 ||
        frame.controls.length > 32 ||
        frame.operations.length > 32) {
      return empty;
    }
    bool signed(Uint8List pk, Uint8List body, Uint8List sig) =>
        verify(pk.toJS, body.toJS, sig.toJS).toDart;
    final result = foldCloudDocumentLog(
      root: root,
      controls: frame.controls,
      operations: frame.operations,
      verifyRoot: (r) => signed(r.ownerPubKey, r.canonicalBytes(), r.signature),
      verifyControl: (c) =>
          c.author == root.owner &&
          signed(c.authorPubKey, c.canonicalBytes(), c.signature),
      verifyOperation: (o) => o.author == me
          ? verifyOwn(
              o.authorPubKey.toJS,
              o.canonicalBytes().toJS,
              o.signature.toJS,
            ).toDart
          : o.author == root.owner &&
                signed(o.authorPubKey, o.canonicalBytes(), o.signature),
    );
    if (!result.rootValid ||
        result.rejectedControls.isNotEmpty ||
        result.rejectedOperations.isNotEmpty ||
        result.withheldOperations.isNotEmpty ||
        result.incompleteEpochs.isNotEmpty) {
      return empty;
    }
    final state =
        result.epochs[root.baseEpoch + result.acceptedControls.length]!;
    var grant = state.epoch;
    while (grant > root.baseEpoch &&
        result.epochs[grant - 1]!.roleOf(me) != null) {
      grant--;
    }
    final info = {
      'grant': grant,
      'id': root.documentId.hex,
      'root': root.recordHash,
      'log': [for (final c in result.acceptedControls) c.recordHash],
      'ops': [for (final o in result.acceptedOperations) o.recordHash],
    };
    final ops = result.acceptedOperations;
    if (ops.length != frame.payloads.length ||
        ops.length != frame.operations.length ||
        result.acceptedControls.length != frame.controls.length) {
      return empty;
    }
    final epochs = <int>{};
    for (final bundle in frame.envelopes) {
      final epoch = result.epochs[bundle.epoch]!;
      if (!epochs.add(bundle.epoch) ||
          bundle.documentId != root.documentId ||
          bundle.bundleHash != epoch.epochEnvelopeHash ||
          bundle.keyCommitment != epoch.epochKeyCommitment) {
        return empty;
      }
    }
    final bundle = frame.envelopes.singleWhere((e) => e.epoch == state.epoch);
    final payloads = {for (final p in frame.payloads) p.operationId: p};
    for (final op in ops) {
      final payload = payloads[op.operationId]!;
      if (op.opType != cloudRichTextOperationType ||
          payload.documentId != root.documentId ||
          payload.membershipEpoch != op.membershipEpoch ||
          payload.payloadHash != op.payloadHash) {
        return empty;
      }
    }
    if (state.roleOf(me) == null) {
      return jsonEncode({...info, 'revoked': true}).toJS;
    }
    final raw =
        open.callAsFunction(null, bundle.envelopeFor(me)!.sealed.toJS)
            as JSUint8Array;
    bytes = raw.toDart;
    key = decodeCloudDocumentEpochKeyPayload(bytes);
    if (key == null ||
        key.documentId != root.documentId ||
        key.epoch != state.epoch ||
        key.keyCommitment != state.epochKeyCommitment) {
      return empty;
    }
    // A grant carries an owner checkpoint under the new key. Prior
    // ciphertext remains hash-bound but the viewer has no key for it.
    final current = ops.where((o) => o.membershipEpoch == state.epoch).toList();
    var checkpoint = false;
    for (final op in current) {
      final plain = await decryptCloudDocumentPayload(
        operation: op,
        payload: payloads[op.operationId]!,
        epochKey: key.key,
      );
      clear[op.operationId] = plain;
      if (CloudRichTextEdit.decode(plain)?.kind ==
          CloudRichTextEditKind.checkpoint) {
        checkpoint = true;
      }
    }
    if (current.length != ops.length && !checkpoint) return empty;
    final view = materializeCloudRichText(
      operations: current,
      cleartextByOperationId: clear,
      checkpointOwner: root.owner,
    );
    if (view.invalidOperationIds.isNotEmpty ||
        view.unavailableOperationIds.isNotEmpty ||
        view.hasConcurrentRecovery) {
      return empty;
    }
    final editable =
        state.roleOf(me) == CloudDocumentRole.editor &&
        state.members.length == 2 &&
        ops.length < 32;
    final draft = data['draft'];
    if (draft == null) {
      return jsonEncode({
        ...info,
        'text': view.text,
        'editable': editable,
      }).toJS;
    }
    if (!editable ||
        draft is! String ||
        draft.trim().isEmpty ||
        utf8.encode(draft).length > 1024) {
      return empty;
    }
    final mine = ops.where((o) => o.author == me).toList()
      ..sort((a, b) => a.seq.compareTo(b.seq));
    final last = mine.lastOrNull;
    final base = root.baseAuthorFrontier[me.hex];
    final parents = ops.map((o) => o.operationId).toSet()
      ..removeAll(ops.expand((o) => o.parentOperationIds));
    final random = Random.secure();
    final op = CloudDocumentOperation(
      documentId: root.documentId,
      membershipEpoch: state.epoch,
      author: me,
      seq: (last?.seq ?? base?.seq ?? -1) + 1,
      prevAuthorHash: last?.recordHash ?? base?.hash ?? '',
      operationId: List.generate(
        32,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join(),
      parentOperationIds: parents.toList()..sort(),
      opType: cloudRichTextOperationType,
      payloadHash: '0' * 64,
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
      authorPubKey: Uint8List(32),
      signature: Uint8List(64),
    );
    final change = clear[op.operationId] = CloudRichTextEdit.insert(
      afterAtomId: view.atoms.lastOrNull?.id,
      text: view.text.isEmpty ? draft : '\n$draft',
    ).encode();
    final encrypted = await encryptCloudDocumentPayload(
      operation: op,
      clearText: change,
      epochKey: key.key,
    );
    final unsigned = op.withPayloadHash(encrypted.payloadHash);
    final row = unsigned.withSignature(
      signRow(unsigned.canonicalBytes().toJS).toDart,
      base64Decode(data['pk']),
    );
    final delta = CloudDocumentFrame(
      kind: CloudDocumentFrameKind.delta,
      root: root,
      controls: frame.controls,
      operations: [...frame.operations, row],
      envelopes: frame.envelopes,
      payloads: [...frame.payloads, encrypted],
    );
    return jsonEncode({'delta': delta.toJson()}).toJS;
  } catch (_) {
    return empty;
  } finally {
    for (final b in clear.values) {
      b.fillRange(0, b.length, 0);
    }
    if (bytes != null) bytes.fillRange(0, bytes.length, 0);
    if (key != null) key.key.fillRange(0, key.key.length, 0);
  }
}
