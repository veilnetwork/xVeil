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
    final peer = NodeId.fromHex(data['peer']);
    if (data['create'] != null) {
      return jsonEncode(
        await _createShared(me, peer, base64Decode(data['pk']), data['create']),
      ).toJS;
    }
    final frame = CloudDocumentFrame.fromJson(data['frame'])!;
    // Do not receipt extensions this client does not understand.
    if (frame.encode() != jsonEncode(data['frame'])) return empty;
    final root = frame.root;
    final controlsOnly =
        frame.kind == CloudDocumentFrameKind.snapshot &&
        frame.operations.isEmpty &&
        frame.payloads.isEmpty &&
        frame.envelopes.isEmpty &&
        frame.controls.isNotEmpty;
    final rich = root.kind == CloudDocumentKind.note;
    final type = rich
        ? cloudRichTextOperationType
        : cloudCollectionOperationType(root.kind);
    final owned = data['owned'] == true;
    if (me == peer ||
        root.owner != (owned ? me : peer) ||
        root.kind == CloudDocumentKind.fileCollection ||
        type == null ||
        root.codec !=
            (rich ? cloudRichTextCodecV1 : cloudCollectionCodec(root.kind)) ||
        frame.controls.length > (controlsOnly ? 128 : 32) ||
        frame.operations.length >
            (frame.controls.lastOrNull?.op == CloudDocumentControlOp.revoke
                ? 33
                : 32)) {
      return empty;
    }
    bool signed(Uint8List pk, Uint8List body, Uint8List sig) => owned
        ? verifyOwn(pk.toJS, body.toJS, sig.toJS).toDart
        : verify(pk.toJS, body.toJS, sig.toJS).toDart;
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
          : o.author == peer &&
                verify(
                  o.authorPubKey.toJS,
                  o.canonicalBytes().toJS,
                  o.signature.toJS,
                ).toDart,
    );
    if (!result.rootValid ||
        result.rejectedControls.isNotEmpty ||
        result.rejectedOperations.isNotEmpty ||
        result.withheldOperations.isNotEmpty ||
        (!controlsOnly && result.incompleteEpochs.isNotEmpty)) {
      return empty;
    }
    final state =
        result.epochs[root.baseEpoch + result.acceptedControls.length]!;
    final access = data['access'] as String?;
    final peerRole = state.roleOf(peer)?.name;
    if (access != null &&
        (!owned ||
            (peerRole == null && access == 'revoke') ||
            access == peerRole ||
            data['draft'] != null ||
            !const ['editor', 'viewer', 'revoke'].contains(access) ||
            (access != 'revoke' && frame.operations.length >= 32))) {
      return empty;
    }
    if (owned && state.members.length != (peerRole == null ? 1 : 2)) {
      return empty;
    }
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
    if (controlsOnly) {
      // Closed frontiers cannot be reconstructed without content. The
      // signed control chain alone may REMOVE access, never grant it,
      // confirm a delivery or make any operation visible.
      final last = result.acceptedControls.last;
      if (state.roleOf(me) != null ||
          last.op != CloudDocumentControlOp.revoke ||
          last.target != me ||
          result.acceptedControls.length != frame.controls.length) {
        return empty;
      }
      return jsonEncode({...info, 'revoked': true}).toJS;
    }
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
      if (op.opType != type ||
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
      if (op.author == root.owner &&
          (rich
              ? CloudRichTextEdit.decode(plain)?.kind ==
                    CloudRichTextEditKind.checkpoint
              : CloudCollectionEdit.decode(
                      plain,
                      documentKind: root.kind,
                    )?.kind ==
                    CloudCollectionEditKind.checkpoint)) {
        checkpoint = true;
      }
    }
    if (current.length != ops.length && !checkpoint) return empty;
    final editable =
        (owned || state.roleOf(me) == CloudDocumentRole.editor) &&
        state.members.length == 2 &&
        ops.length < 32;
    final draft = data['draft'];
    if (draft != null &&
        (!editable || draft is! String || draft.trim().isEmpty)) {
      return empty;
    }
    final random = Random.secure();
    String randomId() => List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final display = {
      ...info,
      'editable': editable,
      if (owned) 'access': peerRole ?? 'revoke',
      'editor': owned || state.roleOf(me) == CloudDocumentRole.editor,
    };
    final Uint8List change;
    if (rich) {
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
      if (access != null) {
        return jsonEncode(
          await _changeAccess(
            frame,
            peer,
            base64Decode(data['pk']),
            access,
            CloudRichTextEdit.checkpoint(
              text: view.text,
              styles: view.atoms.map((a) => a.style).toList(),
            ).encode(),
          ),
        ).toJS;
      }
      if (draft == null) {
        return jsonEncode({...display, 'text': view.text}).toJS;
      }
      if (utf8.encode(draft).length > 1024) return empty;
      change = CloudRichTextEdit.insert(
        afterAtomId: view.atoms.lastOrNull?.id,
        text: view.text.isEmpty ? draft : '\n$draft',
      ).encode();
    } else {
      final view = materializeCloudCollection(
        documentKind: root.kind,
        owner: root.owner,
        operations: current,
        cleartextByOperationId: clear,
      );
      if (view.invalidOperationIds.isNotEmpty ||
          view.unavailableOperationIds.isNotEmpty) {
        return empty;
      }
      if (access != null) {
        return jsonEncode(
          await _changeAccess(
            frame,
            peer,
            base64Decode(data['pk']),
            access,
            CloudCollectionEdit.checkpoint(view.rows).encode(),
          ),
        ).toJS;
      }
      final rows = view.rows.toList();
      final sortKey = root.kind == CloudDocumentKind.taskList
          ? 'position'
          : 'start';
      rows.sort((a, b) {
        final order = (a.fields[sortKey] as int).compareTo(
          b.fields[sortKey] as int,
        );
        return order == 0 ? a.id.compareTo(b.id) : order;
      });
      if (draft == null) {
        return jsonEncode({
          ...display,
          'kind': root.kind.name,
          'rows': [
            for (final row in rows) {'id': row.id, ...row.fields},
          ],
        }).toJS;
      }
      final request = jsonDecode(draft) as Map<String, dynamic>;
      final id = request['id'] as String?;
      final existing = id == null ? null : rows.singleWhere((r) => r.id == id);
      if (request['delete'] == true) {
        if (existing == null || request.length != 2) return empty;
        change = CloudCollectionEdit.delete(existing.id).encode();
      } else {
        final fields = request['fields'] as Map<String, dynamic>;
        final row = CloudCollectionRow(
          id: id ?? randomId(),
          fields: {...?existing?.fields, ...fields},
        );
        if (fields.isEmpty ||
            (root.kind == CloudDocumentKind.taskList
                ? CloudTask.fromRow(row) == null
                : CloudCalendarEvent.fromRow(row) == null)) {
          return empty;
        }
        change =
            (existing == null
                    ? CloudCollectionEdit.create(row.id, fields)
                    : CloudCollectionEdit.patch(row.id, fields))
                .encode();
      }
    }
    final mine = ops.where((o) => o.author == me).toList()
      ..sort((a, b) => a.seq.compareTo(b.seq));
    final last = mine.lastOrNull;
    final base = root.baseAuthorFrontier[me.hex];
    final parents = ops.map((o) => o.operationId).toSet()
      ..removeAll(ops.expand((o) => o.parentOperationIds));
    final op = CloudDocumentOperation(
      documentId: root.documentId,
      membershipEpoch: state.epoch,
      author: me,
      seq: (last?.seq ?? base?.seq ?? -1) + 1,
      prevAuthorHash: last?.recordHash ?? base?.hash ?? '',
      operationId: randomId(),
      parentOperationIds: parents.toList()..sort(),
      opType: type,
      payloadHash: '0' * 64,
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
      authorPubKey: Uint8List(32),
      signature: Uint8List(64),
    );
    clear[op.operationId] = change;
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
