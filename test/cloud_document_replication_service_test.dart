import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:math';

import 'package:crypto/crypto.dart' show sha256;
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/core/boot_session_clock.dart';
import 'package:xveil/core/error_journal.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/veil_mailbox.dart';
import 'package:xveil/domain/cloud_capability.dart';
import 'package:xveil/domain/cloud_collection_crdt.dart';
import 'package:xveil/domain/content_manifest.dart';
import 'package:xveil/state/cloud_capability_service.dart'
    show CloudCapabilityEndpointPort, CloudCapabilityNetworkPort;
import 'package:xveil/domain/cloud_document.dart';
import 'package:xveil/domain/cloud_document_replication.dart';
import 'package:xveil/domain/cloud_document_payload.dart';
import 'package:xveil/domain/cloud_rich_text_crdt.dart';
import 'package:xveil/state/cloud_document_envelope_service.dart';
import 'package:xveil/state/cloud_document_crypto.dart';
import 'package:xveil/state/cloud_document_replication_service.dart';
import 'package:xveil/state/cloud_document_store.dart';

import 'support/fake_hv_container.dart';

String _hash(int byte) => List.filled(
  32,
  byte,
).map((value) => value.toRadixString(16).padLeft(2, '0')).join();

NodeId _id(int byte) => NodeId.fromHex(_hash(byte));
Uint8List _bytes(int byte, int count) =>
    Uint8List.fromList(List.filled(count, byte));

class _Fixture {
  _Fixture({
    required this.bundle,
    required this.owner,
    required this.editor,
    required this.envelopeService,
  });

  final CloudDocumentStoredBundle bundle;
  final NodeId owner;
  final NodeId editor;
  final CloudDocumentEnvelopeService envelopeService;
}

class _Signer implements CloudDocumentSigner {
  _Signer(this.selfId, this.byte);

  @override
  final NodeId selfId;
  final int byte;

  @override
  CloudDocumentRoot signRoot(CloudDocumentRoot unsigned) =>
      unsigned.withSignature(_bytes(byte, 64), _bytes(byte, 32));

  @override
  CloudDocumentControlEntry signControl(CloudDocumentControlEntry unsigned) =>
      unsigned.withSignature(_bytes(byte, 64), _bytes(byte, 32));

  @override
  CloudDocumentOperation signOperation(CloudDocumentOperation unsigned) =>
      unsigned.withSignature(_bytes(byte, 64), _bytes(byte, 32));

  @override
  CloudDocumentQuiescenceAck signQuiescenceAck(
    CloudDocumentQuiescenceAck unsigned,
  ) => unsigned.withSignature(_bytes(byte, 64), _bytes(byte, 32));
}

class _DelayedCutSigner extends _Signer {
  _DelayedCutSigner(super.selfId, super.byte, this.onCut);
  final void Function() onCut;

  @override
  CloudDocumentRoot signRoot(CloudDocumentRoot unsigned) {
    if (unsigned.generation > 0) onCut();
    return super.signRoot(unsigned);
  }
}

Future<_Fixture> _fixture() async {
  final owner = _id(1);
  final editor = _id(2);
  final documentId = _id(10);
  final envelopeService = CloudDocumentEnvelopeService(
    LoopbackMailboxCrypto(senderForOpen: owner),
  );
  final epoch0Key = _bytes(30, 32);
  final epoch0 = await envelopeService.sealEpoch(
    documentId: documentId,
    epoch: 0,
    epochKey: epoch0Key,
    recipients: [owner],
  );
  final epoch1Key = _bytes(31, 32);
  final epoch1 = await envelopeService.sealEpoch(
    documentId: documentId,
    epoch: 1,
    epochKey: epoch1Key,
    recipients: [owner, editor],
  );
  final root = CloudDocumentRoot(
    documentId: documentId,
    owner: owner,
    ownerPubKey: _bytes(1, 32),
    kind: CloudDocumentKind.note,
    codec: 'xveil.note.rga.v1',
    epochKeyCommitment: epoch0.keyCommitment,
    epochEnvelopeHash: epoch0.bundleHash,
    controlLogRoot: _hash(40),
    createdAtMs: 1000,
    signature: _bytes(1, 64),
  );
  final grant = CloudDocumentControlEntry(
    documentId: documentId,
    author: owner,
    seq: 0,
    prevControlHash: root.controlLogRoot,
    controlId: _hash(50),
    membershipEpoch: 0,
    nextEpoch: 1,
    op: CloudDocumentControlOp.grant,
    target: editor,
    role: CloudDocumentRole.editor,
    epochKeyCommitment: epoch1.keyCommitment,
    epochEnvelopeHash: epoch1.bundleHash,
    closedEpochFrontier: const {},
    createdAtMs: 1100,
    authorPubKey: _bytes(1, 32),
    signature: _bytes(1, 64),
  );
  return _Fixture(
    owner: owner,
    editor: editor,
    envelopeService: envelopeService,
    bundle: CloudDocumentStoredBundle(
      root: root,
      controls: [grant],
      operations: const [],
      envelopes: [epoch0, epoch1],
      localEpochKeys: {0: epoch0Key, 1: epoch1Key},
    ),
  );
}

CloudDocumentReplicationService _service({
  required NodeId self,
  required CloudDocumentStore store,
  required CloudDocumentEnvelopeService envelopes,
  required List<({NodeId peer, String documentId, String json})> sent,
  CloudDocumentSigner? signer,
  CloudDocumentFrameSender? frameSender,
  CloudDocumentAcceptedContact? acceptedContact,
  Random? random,
  bool Function(CloudDocumentQuiescenceAck)? verifyQuiescenceAck,
  int automaticCompactionEntries = defaultCloudDocumentAutoCompactionEntries,
  Duration automaticQuiescenceDelay = const Duration(seconds: 2),
  DateTime Function()? now,
  Duration Function()? elapsed,
  Future<BootSessionClock?> Function()? bootClock,
}) => CloudDocumentReplicationService(
  localNodeId: self,
  ourCertVersion: 0,
  store: store,
  envelopes: envelopes,
  sendFrame:
      frameSender ??
      (peer, documentId, json) async {
        sent.add((peer: peer, documentId: documentId, json: json));
      },
  signer: signer,
  acceptedContact: acceptedContact,
  random: random,
  verifyRoot: (_) => true,
  verifyControl: (_) => true,
  verifyOperation: (_) => true,
  verifyQuiescenceAck: verifyQuiescenceAck ?? (_) => true,
  now: now ?? () => DateTime.fromMillisecondsSinceEpoch(9000),
  elapsed: elapsed,
  bootClock: bootClock ?? () async => null,
  automaticCompactionEntries: automaticCompactionEntries,
  automaticQuiescenceDelay: automaticQuiescenceDelay,
);

Future<CloudDocumentStore> _openStore(FakeHvContainer container) async {
  final storage = container.storage();
  await storage.open(password: 'pw', createIfMissing: true);
  return CloudDocumentStore(storage);
}

Future<
  ({CloudDocumentOperation operation, CloudDocumentEncryptedPayload payload})
>
_sealedOperation({
  required CloudDocumentOperation unsigned,
  required Uint8List key,
}) async {
  final payload = await encryptCloudDocumentPayload(
    operation: unsigned,
    clearText: _bytes(unsigned.seq + 1, 12),
    epochKey: key,
  );
  return (
    operation: unsigned.withPayloadHash(payload.payloadHash),
    payload: payload,
  );
}

void main() {
  test('editor evidence is bounded and confined to v2 deltas', () async {
    final fixture = await _fixture();
    final frame = CloudDocumentFrame(
      kind: CloudDocumentFrameKind.delta,
      root: fixture.bundle.root,
      controls: fixture.bundle.controls,
      operations: fixture.bundle.operations,
      envelopes: fixture.bundle.envelopes,
      payloads: fixture.bundle.payloads,
      editorDocument: _bytes(9, 16384),
    );
    final decoded = CloudDocumentFrame.decode(frame.encode())!;
    expect(decoded.editorDocument, orderedEquals(frame.editorDocument!));
    for (final invalid in [
      {'kind': 'invite'},
      {'v': 1},
      {'editorDocument': null},
      {'editorDocument': ''},
      {'editorDocument': '#'},
      {'editorDocument': base64Encode(_bytes(1, 16385))},
    ]) {
      expect(CloudDocumentFrame.fromJson({...frame.toJson(), ...invalid}), isNull);
    }
  });

  test('only one canonical v2 delegation is accepted per transfer', () async {
    final fixture = await _fixture();
    final frame = CloudDocumentFrame(
      kind: CloudDocumentFrameKind.invite,
      root: fixture.bundle.root,
      controls: fixture.bundle.controls,
      operations: fixture.bundle.operations,
      envelopes: fixture.bundle.envelopes,
      payloads: fixture.bundle.payloads,
      ownerDocument: _bytes(9, 16384),
    );
    final decoded = CloudDocumentFrame.decode(frame.encode())!;
    expect(decoded.ownerDocument, orderedEquals(frame.ownerDocument!));
    expect(decoded.editorDocument, isNull);
    for (final invalid in [
      {'kind': 'delta', 'editorDocument': 'AQ=='},
      {'v': 1},
      {'ownerDocument': null},
      {'ownerDocument': ''},
      {'ownerDocument': '#'},
      {'ownerDocument': base64Encode(_bytes(1, 16385))},
    ]) {
      expect(CloudDocumentFrame.fromJson({...frame.toJson(), ...invalid}), isNull);
    }
  });

  test('quiescence frame codec is versioned, bounded and root-bound', () async {
    final fixture = await _fixture();
    final ack = CloudDocumentQuiescenceAck(
      documentId: fixture.bundle.root.documentId,
      rootHash: fixture.bundle.root.recordHash,
      generation: fixture.bundle.root.generation,
      stateHash: _hash(91),
      roundId: _hash(92),
      author: fixture.editor,
      issuedAtMs: 9000,
      authorPubKey: _bytes(2, 32),
      signature: _bytes(2, 64),
    );
    final frame = CloudDocumentFrame(
      kind: CloudDocumentFrameKind.quiescenceAck,
      root: fixture.bundle.root,
      controls: const [],
      operations: const [],
      envelopes: const [],
      quiescenceAck: ack,
      quiescenceId: _hash(92),
    );
    final decoded = CloudDocumentFrame.decode(frame.encode())!;
    expect(decoded.kind, CloudDocumentFrameKind.quiescenceAck);
    expect(decoded.quiescenceAck!.stateHash, _hash(91));
    expect(decoded.quiescenceAck!.canonicalBytes(), ack.canonicalBytes());

    final badState = Map<String, dynamic>.from(frame.toJson());
    badState['ack'] = Map<String, dynamic>.from(badState['ack'] as Map)
      ..['state'] = '00';
    expect(CloudDocumentFrame.fromJson(badState), isNull);
    final wrongVersionKind = Map<String, dynamic>.from(frame.toJson())
      ..['kind'] = CloudDocumentFrameKind.snapshot.name
      ..remove('ack');
    expect(CloudDocumentFrame.fromJson(wrongVersionKind), isNull);
    final proposalWithAck = Map<String, dynamic>.from(frame.toJson())
      ..['kind'] = CloudDocumentFrameKind.quiescence.name;
    expect(CloudDocumentFrame.fromJson(proposalWithAck), isNull);
    fixture.bundle.wipeLocalEpochKeys();
  });

  test(
    'members without mutual contacts converge through durable owner fanout after restart',
    () async {
      final fixture = await _DocumentRelayFixture.open();
      addTearDown(fixture.close);
      final id = fixture.id;
      final left = await fixture.left.appendRichTextEdits(id, [
        CloudRichTextEdit.insert(afterAtomId: null, text: 'left branch'),
      ]);
      final right = await fixture.right.appendRichTextEdits(id, [
        CloudRichTextEdit.insert(afterAtomId: null, text: 'right branch'),
      ]);
      expect(left!.fullyQueued, isTrue);
      expect(right!.fullyQueued, isTrue);
      expect(fixture.leftSent.map((row) => row.peer), [fixture.ownerId]);
      expect(fixture.rightSent.map((row) => row.peer), [fixture.ownerId]);
      final leftDelta = fixture.leftSent.single.json;
      final rightDelta = fixture.rightSent.single.json;
      expect(await fixture.owner.ingest(fixture.leftId, leftDelta), isTrue);
      expect(
        fixture.ownerSent,
        isEmpty,
        reason: 'inbound commit does not await fanout',
      );
      var pending = (await fixture.ownerStore.load(id))!;
      expect(pending.pendingPublications.keys, [fixture.rightId.hex]);
      expect(pending.ownerFanoutState, isNotNull);
      pending.wipeLocalEpochKeys();
      fixture.refuseRight = true;
      await fixture.owner.retryPendingPublications();
      expect(fixture.ownerSent, isEmpty);
      pending = (await fixture.ownerStore.load(id))!;
      expect(pending.pendingPublications.keys, [fixture.rightId.hex]);
      pending.wipeLocalEpochKeys();
      await fixture.restartOwner();
      fixture.refuseRight = false;
      expect(await fixture.owner.ingest(fixture.rightId, rightDelta), isTrue);
      pending = (await fixture.ownerStore.load(id))!;
      expect(pending.pendingPublications.keys.toSet(), {
        fixture.leftId.hex,
        fixture.rightId.hex,
      });
      pending.wipeLocalEpochKeys();
      await fixture.owner.retryPendingPublications();
      expect(fixture.ownerSent.map((row) => row.peer).toSet(), {
        fixture.leftId,
        fixture.rightId,
      });
      for (final row in fixture.ownerSent) {
        final recipient = row.peer == fixture.leftId
            ? fixture.left
            : fixture.right;
        expect(await recipient.ingest(fixture.ownerId, row.json), isTrue);
      }
      final expected = (await fixture.owner.loadRichText(id))!.snapshot.text;
      expect(expected, contains('left branch'));
      expect(expected, contains('right branch'));
      expect((await fixture.left.loadRichText(id))!.snapshot.text, expected);
      expect((await fixture.right.loadRichText(id))!.snapshot.text, expected);
      // A delayed duplicate cannot consume another A/B slot or repeat relay.
      final oldRevision = (await fixture.ownerStore.load(id))!.storageRevision;
      final leftRow = fixture.ownerSent.singleWhere(
        (row) => row.peer == fixture.leftId,
      );
      final memberRevision = (await fixture.leftStore.load(
        id,
      ))!.storageRevision;
      fixture.ownerSent.clear();
      expect(await fixture.owner.ingest(fixture.leftId, leftDelta), isTrue);
      expect(await fixture.left.ingest(fixture.ownerId, leftRow.json), isTrue);
      await fixture.owner.retryPendingPublications();
      expect(fixture.ownerSent, isEmpty);
      expect((await fixture.ownerStore.load(id))!.storageRevision, oldRevision);
      expect(
        (await fixture.leftStore.load(id))!.storageRevision,
        memberRevision,
      );
    },
  );

  test(
    'direct contact route still works while owner admission is unavailable',
    () async {
      final fixture = await _DocumentRelayFixture.open();
      addTearDown(fixture.close);
      fixture.leftDirectRight = true;
      fixture.refuseOwner = true;
      final id = fixture.id;
      final result = await fixture.left.appendRichTextEdits(id, [
        CloudRichTextEdit.insert(afterAtomId: null, text: 'direct edit'),
      ]);
      expect(result!.failedRecipients, [fixture.ownerId]);
      expect(fixture.leftSent.map((row) => row.peer), [fixture.rightId]);
      expect(
        await fixture.right.ingest(
          fixture.leftId,
          fixture.leftSent.single.json,
        ),
        isTrue,
      );
      expect(
        (await fixture.right.loadRichText(id))!.snapshot.text,
        'direct edit',
      );
      expect((await fixture.owner.loadRichText(id))!.snapshot.text, isEmpty);
      fixture.leftSent.clear();
      fixture.refuseOwner = false;
      await fixture.left.retryPendingPublications();
      expect(fixture.leftSent.map((row) => row.peer), [fixture.ownerId]);
      expect(
        await fixture.owner.ingest(
          fixture.leftId,
          fixture.leftSent.single.json,
        ),
        isTrue,
      );
      expect(
        (await fixture.owner.loadRichText(id))!.snapshot.text,
        'direct edit',
      );
    },
  );

  test(
    'legacy impossible direct route is settled via owner and repairs unmarked owner state once',
    () async {
      final fixture = await _DocumentRelayFixture.open();
      addTearDown(fixture.close);
      final id = fixture.id;
      // Model a saved legacy document with no fanout watermark and a member
      // whose only unadmitted route is another participant outside contacts.
      final ownerStored = (await fixture.ownerStore.load(id))!;
      await fixture.ownerStore.save(
        CloudDocumentStoredBundle(
          root: ownerStored.root,
          controls: ownerStored.controls,
          operations: ownerStored.operations,
          envelopes: ownerStored.envelopes,
          payloads: ownerStored.payloads,
          localEpochKeys: ownerStored.localEpochKeys,
        ),
      );
      ownerStored.wipeLocalEpochKeys();
      final leftStored = (await fixture.leftStore.load(id))!;
      await fixture.leftStore.save(
        leftStored.withPendingPublications({
          fixture.rightId.hex: CloudDocumentFrameKind.delta,
        }),
      );
      leftStored.wipeLocalEpochKeys();
      fixture.refuseOwner = true;
      await fixture.left.retryPendingPublications();
      expect(fixture.leftSent, isEmpty);
      final waiting = (await fixture.leftStore.load(id))!;
      expect(waiting.pendingPublications.keys, [fixture.rightId.hex]);
      waiting.wipeLocalEpochKeys();
      fixture.refuseOwner = false;
      await fixture.left.retryPendingPublications();
      expect(fixture.leftSent.map((row) => row.peer), [fixture.ownerId]);
      final delta = fixture.leftSent.single.json;
      expect((await fixture.leftStore.load(id))!.pendingPublications, isEmpty);
      expect(await fixture.owner.ingest(fixture.leftId, delta), isTrue);
      final planned = (await fixture.ownerStore.load(id))!;
      expect(planned.pendingPublications.keys, [fixture.rightId.hex]);
      final revision = planned.storageRevision;
      planned.wipeLocalEpochKeys();
      expect(await fixture.owner.ingest(fixture.leftId, delta), isTrue);
      expect((await fixture.ownerStore.load(id))!.storageRevision, revision);
      await fixture.owner.retryPendingPublications();
      expect(fixture.ownerSent.map((row) => row.peer), [fixture.rightId]);
      fixture.ownerSent.clear();
      expect(await fixture.owner.ingest(fixture.leftId, delta), isTrue);
      await fixture.owner.retryPendingPublications();
      expect(fixture.ownerSent, isEmpty);
    },
  );

  test(
    'hosted owner promptly schedules durable fanout outside inbound commit',
    () async {
      final fixture = await _DocumentRelayFixture.open();
      addTearDown(fixture.close);
      await fixture.left.appendRichTextEdits(fixture.id, [
        CloudRichTextEdit.insert(afterAtomId: null, text: 'scheduled edit'),
      ]);
      final arrived = Completer<void>();
      var ingressReturned = false;
      fixture.onOwnerSend = (peer) {
        if (peer == fixture.rightId && !arrived.isCompleted) {
          expect(ingressReturned, isTrue);
          arrived.complete();
        }
      };
      fixture.owner.startPublicationRetry();
      expect(
        await fixture.owner.ingest(
          fixture.leftId,
          fixture.leftSent.single.json,
        ),
        isTrue,
      );
      ingressReturned = true;
      await arrived.future.timeout(const Duration(seconds: 2));
      expect(fixture.ownerSent.map((row) => row.peer), [fixture.rightId]);
    },
  );

  test(
    'pending invitation preserves later owner edits and ignores older offer',
    () async {
      final ownerStore = await _openStore(FakeHvContainer());
      final recipientStore = await _openStore(FakeHvContainer());
      final owner = _id(1), peer = _id(2);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final sent = <({NodeId peer, String documentId, String json})>[];
      final ownerService = _service(
        self: owner,
        store: ownerStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(181),
      );
      final recipient = _service(
        self: peer,
        store: recipientStore,
        envelopes: envelopes,
        sent: [],
      );
      addTearDown(() async {
        await ownerService.close();
        await recipient.close();
      });
      final id = (await ownerService.createDocument())!.documentId;
      await ownerService.grant(id, peer, CloudDocumentRole.editor);
      final invite = sent.removeLast().json;
      await ownerService.appendRichTextEdits(id, [
        CloudRichTextEdit.insert(afterAtomId: null, text: 'latest edit'),
      ]);
      final delta = sent.removeLast().json;
      expect(await recipient.ingest(owner, invite), isTrue);
      expect(await recipient.ingest(owner, delta), isTrue);
      expect(await recipient.ingest(owner, invite), isFalse);
      expect(
        await recipientStore.load(id),
        isNull,
        reason: 'pending updates never open or persist epoch keys',
      );
      expect(
        (await recipient.pendingInvites()).single.frame.operations,
        isNotEmpty,
      );
      expect(await recipient.adopt(id), isTrue);
      expect((await recipient.loadRichText(id))!.snapshot.text, 'latest edit');
    },
  );

  test(
    'owner update before initial offer survives restart without implicit adoption',
    () async {
      final ownerStorage = FakeHvContainer().storage();
      await ownerStorage.open(password: 'pw', createIfMissing: true);
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final store = CloudDocumentStore(storage);
      final owner = _id(1), peer = _id(2);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final sent = <({NodeId peer, String documentId, String json})>[];
      final ownerService = _service(
        self: owner,
        store: CloudDocumentStore(ownerStorage),
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(201),
      );
      final recipient = _service(
        self: peer,
        store: store,
        envelopes: envelopes,
        sent: [],
      );
      addTearDown(() async {
        await ownerService.close();
        await ownerStorage.close();
      });
      final id = (await ownerService.createDocument())!.documentId;
      await ownerService.grant(id, peer, CloudDocumentRole.editor);
      final offer = sent.removeLast().json;
      await ownerService.rotateEpoch(id);
      final rotated = sent.removeLast().json;
      await ownerService.appendRichTextEdits(id, [
        CloudRichTextEdit.insert(afterAtomId: null, text: 'not lost'),
      ]);
      final delta = sent.removeLast().json;
      expect(await recipient.ingest(_id(9), delta), isFalse);
      expect(await store.loadPendingInvite(id), isNull);
      expect(await recipient.ingest(owner, delta), isTrue);
      // An older snapshot on the same epoch cannot erase the newer edits.
      expect(await recipient.ingest(owner, rotated), isFalse);
      final provisional = (await store.loadPendingInvite(id))!;
      expect(provisional.awaitingInvite, isTrue);
      expect(provisional.actionable, isFalse);
      expect(provisional.frame.kind, CloudDocumentFrameKind.snapshot);
      expect(await recipient.pendingInvites(), isEmpty);
      expect(await recipient.adopt(id), isFalse);
      expect(await store.load(id), isNull);
      await recipient.close();
      await storage.close();
      final reopened = container.storage();
      await reopened.open(password: 'pw');
      final reopenedStore = CloudDocumentStore(reopened);
      final restarted = _service(
        self: peer,
        store: reopenedStore,
        envelopes: envelopes,
        sent: [],
      );
      addTearDown(() async {
        await restarted.close();
        await reopened.close();
      });
      expect(await restarted.pendingInvites(), isEmpty);
      expect(await restarted.adopt(id), isFalse);
      expect(await restarted.ingest(owner, offer), isTrue);
      expect((await restarted.pendingInvites()).single.actionable, isTrue);
      expect(await restarted.adopt(id), isTrue);
      expect((await restarted.loadRichText(id))!.snapshot.text, 'not lost');
      expect((await restarted.listDocuments()).single.currentEpoch, 2);
    },
  );

  for (final oldInviteFirst in [false, true]) {
    test(
      'later membership cannot be activated by a cancelled offer (old invite first: $oldInviteFirst)',
      () async {
        final ownerStorage = FakeHvContainer().storage();
        final storage = FakeHvContainer().storage();
        await ownerStorage.open(password: 'pw', createIfMissing: true);
        await storage.open(password: 'pw', createIfMissing: true);
        final store = CloudDocumentStore(storage);
        final owner = _id(1), peer = _id(2);
        final envelopes = CloudDocumentEnvelopeService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        );
        final sent = <({NodeId peer, String documentId, String json})>[];
        final ownerService = _service(
          self: owner,
          store: CloudDocumentStore(ownerStorage),
          envelopes: envelopes,
          sent: sent,
          signer: _Signer(owner, 1),
          random: Random(202),
        );
        final recipient = _service(
          self: peer,
          store: store,
          envelopes: envelopes,
          sent: [],
        );
        addTearDown(() async {
          await ownerService.close();
          await recipient.close();
          await ownerStorage.close();
          await storage.close();
        });
        final id = (await ownerService.createDocument())!.documentId;
        await ownerService.grant(id, peer, CloudDocumentRole.viewer);
        final oldOffer = sent.removeLast().json;
        if (oldInviteFirst) {
          expect(await recipient.ingest(owner, oldOffer), isTrue);
          expect(await recipient.pendingInvites(), hasLength(1));
        }
        await ownerService.revoke(id, peer);
        sent.clear(); // the withdrawal is delayed by the network
        await ownerService.grant(id, peer, CloudDocumentRole.editor);
        final newOffer = sent.removeLast().json;
        await ownerService.appendRichTextEdits(id, [
          CloudRichTextEdit.insert(afterAtomId: null, text: 'new grant'),
        ]);
        expect(await recipient.ingest(owner, sent.removeLast().json), isTrue);
        expect(await recipient.pendingInvites(), isEmpty);
        expect((await store.loadPendingInvite(id))!.awaitingInvite, isTrue);
        expect(await recipient.ingest(owner, oldOffer), isFalse);
        expect(await recipient.adopt(id), isFalse);
        expect(await recipient.ingest(owner, newOffer), isTrue);
        expect(await recipient.adopt(id), isTrue);
        expect((await recipient.loadRichText(id))!.snapshot.text, 'new grant');
        expect((await recipient.listDocuments()).single.currentEpoch, 3);
      },
    );
  }

  test(
    'delayed offer authorizes a directly compacted provisional snapshot',
    () async {
      final ownerStorage = FakeHvContainer().storage();
      final storage = FakeHvContainer().storage();
      await ownerStorage.open(password: 'pw', createIfMissing: true);
      await storage.open(password: 'pw', createIfMissing: true);
      final owner = _id(1), peer = _id(2);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final sent = <({NodeId peer, String documentId, String json})>[];
      final ownerService = _service(
        self: owner,
        store: CloudDocumentStore(ownerStorage),
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(203),
      );
      final recipient = _service(
        self: peer,
        store: CloudDocumentStore(storage),
        envelopes: envelopes,
        sent: [],
      );
      addTearDown(() async {
        await ownerService.close();
        await recipient.close();
        await ownerStorage.close();
        await storage.close();
      });
      final id = (await ownerService.createDocument())!.documentId;
      await ownerService.grant(id, peer, CloudDocumentRole.viewer);
      final offer = sent.removeLast().json;
      await ownerService.appendRichTextEdits(id, [
        CloudRichTextEdit.insert(afterAtomId: null, text: 'compacted state'),
      ]);
      expect((await ownerService.compactDocument(id))!.generation, 1);
      expect(await recipient.ingest(owner, sent.removeLast().json), isTrue);
      expect(await recipient.pendingInvites(), isEmpty);
      expect(await recipient.ingest(owner, offer), isTrue);
      expect(await recipient.adopt(id), isTrue);
      expect(
        (await recipient.loadRichText(id))!.snapshot.text,
        'compacted state',
      );
      expect((await recipient.listDocuments()).single.root.generation, 1);
    },
  );

  for (final offerFirst in [false, true]) {
    test(
      'withdrawn adopted document requires explicit adoption of a new grant (offer first: $offerFirst)',
      () async {
        final ownerStorage = FakeHvContainer().storage();
        final storage = FakeHvContainer().storage();
        await ownerStorage.open(password: 'pw', createIfMissing: true);
        await storage.open(password: 'pw', createIfMissing: true);
        final store = CloudDocumentStore(storage);
        final owner = _id(1), peer = _id(2);
        final envelopes = CloudDocumentEnvelopeService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        );
        final sent = <({NodeId peer, String documentId, String json})>[];
        final service = _service(
          self: owner,
          store: CloudDocumentStore(ownerStorage),
          envelopes: envelopes,
          sent: sent,
          signer: _Signer(owner, 1),
          random: Random(204),
        );
        final recipient = _service(
          self: peer,
          store: store,
          envelopes: envelopes,
          sent: [],
        );
        addTearDown(() async {
          await service.close();
          await recipient.close();
          await ownerStorage.close();
          await storage.close();
        });
        final id = (await service.createDocument())!.documentId;
        await service.grant(id, peer, CloudDocumentRole.viewer);
        expect(await recipient.ingest(owner, sent.removeLast().json), isTrue);
        expect(await recipient.adopt(id), isTrue);
        await service.revoke(id, peer);
        expect(await recipient.ingest(owner, sent.removeLast().json), isTrue);
        expect((await recipient.listDocuments()).single.localRole, isNull);
        await service.grant(id, peer, CloudDocumentRole.editor);
        final offer = sent.removeLast().json;
        if (offerFirst) expect(await recipient.ingest(owner, offer), isTrue);
        await service.appendRichTextEdits(id, [
          CloudRichTextEdit.insert(afterAtomId: null, text: 'new access'),
        ]);
        final delta = sent.removeLast().json;
        if (offerFirst) {
          expect(await recipient.ingest(owner, delta), isTrue);
        } else {
          // A quiescence proposal is also signed full state. Receiving it
          // before the offer must not implicitly open the new epoch or ACK.
          expect(await service.requestQuiescence(id, ignoreThreshold: true), isTrue);
          expect(CloudDocumentFrame.decode(sent.single.json)!.kind, CloudDocumentFrameKind.quiescence);
          expect(await recipient.ingest(owner, sent.removeLast().json), isTrue);
        }
        final historical = (await store.load(id))!;
        expect(historical.localEpochKeys.containsKey(3), isFalse);
        historical.wipeLocalEpochKeys();
        expect((await recipient.listDocuments()).single.localRole, isNull);
        expect((await recipient.listDocuments()).single.currentEpoch, 2);
        if (!offerFirst) {
          expect(await recipient.pendingInvites(), isEmpty);
          expect(await recipient.adopt(id), isFalse);
          expect(await recipient.ingest(owner, offer), isTrue);
        }
        expect(await recipient.pendingInvites(), hasLength(1));
        expect(await recipient.adopt(id), isTrue);
        expect(
          (await recipient.listDocuments()).single.localRole,
          CloudDocumentRole.editor,
        );
        expect((await recipient.loadRichText(id))!.snapshot.text, 'new access');
      },
    );
  }

  test(
    'missed removal and regrant fences historical edits and requires exact consent to replace',
    () async {
      final ownerStorage = FakeHvContainer().storage();
      await ownerStorage.open(password: 'pw', createIfMissing: true);
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final owner = _id(1), peer = _id(2);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final sent = <({NodeId peer, String documentId, String json})>[];
      final service = _service(
        self: owner,
        store: CloudDocumentStore(ownerStorage),
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(211),
      );
      final store = CloudDocumentStore(storage);
      final recipient = _service(
        self: peer,
        store: store,
        envelopes: envelopes,
        sent: [],
        signer: _Signer(peer, 2),
        random: Random(212),
      );
      addTearDown(() async {
        await service.close();
        await ownerStorage.close();
      });
      final id = (await service.createDocument())!.documentId;
      await service.grant(id, peer, CloudDocumentRole.editor);
      expect(await recipient.ingest(owner, sent.removeLast().json), isTrue);
      expect(await recipient.adopt(id), isTrue);
      await recipient.appendRichTextEdits(id, [
        CloudRichTextEdit.insert(afterAtomId: null, text: 'local draft'),
      ]);
      await service.revoke(id, peer);
      sent.clear();
      await service.grant(id, peer, CloudDocumentRole.editor);
      final newOffer = sent.removeLast().json;
      await service.appendRichTextEdits(id, [
        CloudRichTextEdit.insert(afterAtomId: null, text: 'new grant'),
      ]);
      expect(await recipient.ingest(owner, sent.removeLast().json), isTrue);
      expect(await recipient.pendingInvites(), isEmpty);
      final historical = (await recipient.loadRichText(id))!;
      expect(historical.snapshot.text, 'local draft');
      expect(historical.canEdit, isFalse);
      expect((await recipient.listDocuments()).single.localRole, isNull);
      expect(
        await recipient.appendRichTextEdits(id, [
          CloudRichTextEdit.insert(afterAtomId: null, text: 'stale edit'),
        ]),
        isNull,
      );
      expect(await recipient.ingest(owner, newOffer), isTrue);
      await recipient.dismissInvite(id);
      expect(await recipient.pendingInvites(), isEmpty);
      expect((await recipient.loadRichText(id))!.canEdit, isFalse);
      expect(await recipient.ingest(owner, newOffer), isTrue);
      await recipient.close();
      await storage.close();
      final reopened = container.storage();
      await reopened.open(password: 'pw');
      final restarted = _service(
        self: peer,
        store: CloudDocumentStore(reopened),
        envelopes: envelopes,
        sent: [],
        signer: _Signer(peer, 2),
      );
      addTearDown(() async {
        await restarted.close();
        await reopened.close();
      });
      expect((await restarted.loadRichText(id))!.snapshot.text, 'local draft');
      expect((await restarted.loadRichText(id))!.canEdit, isFalse);
      Future<CloudDocumentAdoptionConflict> conflict() async {
        try {
          await restarted.adopt(id);
        } on CloudDocumentAdoptionConflict catch (error) {
          return error;
        }
        throw StateError('expected replacement conflict');
      }

      final priorConsent = await conflict();
      await service.appendRichTextEdits(id, [
        CloudRichTextEdit.insert(afterAtomId: null, text: 'later'),
      ]);
      expect(await restarted.ingest(owner, sent.removeLast().json), isTrue);
      expect(await restarted.adopt(id, replaceHistory: priorConsent), isFalse);
      expect((await restarted.loadRichText(id))!.snapshot.text, 'local draft');
      final freshConsent = await conflict();
      expect(await restarted.adopt(id, replaceHistory: freshConsent), isTrue);
      expect((await restarted.loadRichText(id))!.canEdit, isTrue);
      expect(
        (await restarted.loadRichText(id))!.snapshot.text,
        contains('new grant'),
      );
      expect(
        (await restarted.loadRichText(id))!.snapshot.text,
        isNot(contains('local draft')),
      );
    },
  );

  test(
    'withdrawal of a divergent editor keeps its historical branch readable',
    () async {
      final ownerStorage = FakeHvContainer().storage();
      final storage = FakeHvContainer().storage();
      await ownerStorage.open(password: 'pw', createIfMissing: true);
      await storage.open(password: 'pw', createIfMissing: true);
      final owner = _id(1), peer = _id(2);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final sent = <({NodeId peer, String documentId, String json})>[];
      final service = _service(
        self: owner,
        store: CloudDocumentStore(ownerStorage),
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(213),
      );
      final store = CloudDocumentStore(storage);
      final recipient = _service(
        self: peer,
        store: store,
        envelopes: envelopes,
        sent: [],
        signer: _Signer(peer, 2),
        random: Random(214),
      );
      addTearDown(() async {
        await recipient.close();
        await service.close();
        await storage.close();
        await ownerStorage.close();
      });
      final id = (await service.createDocument())!.documentId;
      await service.grant(id, peer, CloudDocumentRole.editor);
      await recipient.ingest(owner, sent.removeLast().json);
      await recipient.adopt(id);
      await recipient.appendRichTextEdits(id, [
        CloudRichTextEdit.insert(afterAtomId: null, text: 'offline branch'),
      ]);
      await service.revoke(id, peer);
      expect(await recipient.ingest(owner, sent.removeLast().json), isTrue);
      expect((await store.loadPendingInvite(id))!.withdrawn, isTrue);
      expect(await recipient.pendingInvites(), isEmpty);
      expect(
        (await recipient.loadRichText(id))!.snapshot.text,
        'offline branch',
      );
      expect((await recipient.loadRichText(id))!.canEdit, isFalse);
      expect(
        await recipient.appendRichTextEdits(id, [
          CloudRichTextEdit.insert(afterAtomId: null, text: 'not saved'),
        ]),
        isNull,
      );
    },
  );

  test(
    'pending interruption fences an admitted edit in another service instance',
    () async {
      final ownerStorage = FakeHvContainer().storage();
      final storage = FakeHvContainer().storage();
      await ownerStorage.open(password: 'pw', createIfMissing: true);
      await storage.open(password: 'pw', createIfMissing: true);
      final owner = _id(1), peer = _id(2);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final sent = <({NodeId peer, String documentId, String json})>[];
      final service = _service(
        self: owner,
        store: CloudDocumentStore(ownerStorage),
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(215),
      );
      final held = _HeldMemberEditStore(storage);
      final first = _service(
        self: peer,
        store: held,
        envelopes: envelopes,
        sent: [],
        signer: _Signer(peer, 2),
      );
      final second = _service(
        self: peer,
        store: CloudDocumentStore(storage),
        envelopes: envelopes,
        sent: [],
      );
      addTearDown(() async {
        if (!held.release.isCompleted) held.release.complete();
        await first.close();
        await second.close();
        await service.close();
        await storage.close();
        await ownerStorage.close();
      });
      final id = (await service.createDocument())!.documentId;
      await service.grant(id, peer, CloudDocumentRole.editor);
      await first.ingest(owner, sent.removeLast().json);
      await first.adopt(id);
      final editing = first.appendRichTextEdits(id, [
        CloudRichTextEdit.insert(afterAtomId: null, text: 'stale'),
      ]);
      final denied = expectLater(
        editing,
        throwsA(isA<CloudDocumentRevisionChanged>()),
      );
      await held.entered.future.timeout(const Duration(seconds: 1));
      try {
        await service.revoke(id, peer);
        sent.clear();
        await service.grant(id, peer, CloudDocumentRole.editor);
        expect(await second.ingest(owner, sent.removeLast().json), isTrue);
      } finally {
        held.release.complete();
      }
      await denied;
      expect(
        (await first.loadRichText(id))!.snapshot.text,
        isNot(contains('stale')),
      );
      expect((await first.loadRichText(id))!.canEdit, isFalse);
    },
  );

  for (final revokeFirst in [false, true]) {
    test(
      'withdrawn unadopted invitation survives restart (revoke first: $revokeFirst)',
      () async {
        final ownerStorage = FakeHvContainer().storage();
        await ownerStorage.open(password: 'pw', createIfMissing: true);
        final container = FakeHvContainer();
        final recipientStorage = container.storage();
        await recipientStorage.open(password: 'pw', createIfMissing: true);
        final recipientStore = CloudDocumentStore(recipientStorage);
        final owner = _id(1), peer = _id(2);
        final envelopes = CloudDocumentEnvelopeService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        );
        final sent = <({NodeId peer, String documentId, String json})>[];
        final service = _service(
          self: owner,
          store: CloudDocumentStore(ownerStorage),
          envelopes: envelopes,
          sent: sent,
          signer: _Signer(owner, 1),
          random: Random(182),
        );
        final recipient = _service(
          self: peer,
          store: recipientStore,
          envelopes: envelopes,
          sent: [],
        );
        addTearDown(() async {
          await service.close();
          await ownerStorage.close();
        });
        final id = (await service.createDocument())!.documentId;
        await service.grant(id, peer, CloudDocumentRole.viewer);
        final invite = sent.removeLast().json;
        await service.revoke(id, peer);
        final revoke = sent.removeLast().json;
        if (!revokeFirst) expect(await recipient.ingest(owner, invite), isTrue);
        expect(await recipient.ingest(owner, revoke), isTrue);
        expect(await recipient.ingest(owner, invite), isFalse);
        expect(await recipient.pendingInvites(), isEmpty);
        expect(await recipient.adopt(id), isFalse);
        expect(await recipientStore.load(id), isNull);
        expect((await recipientStore.loadPendingInvite(id))!.withdrawn, isTrue);
        await recipient.close();
        await recipientStorage.close();
        final reopened = container.storage();
        await reopened.open(password: 'pw');
        final restartedStore = CloudDocumentStore(reopened);
        final restarted = _service(
          self: peer,
          store: restartedStore,
          envelopes: envelopes,
          sent: [],
        );
        addTearDown(() async {
          await restarted.close();
          await reopened.close();
        });
        await restarted.dismissInvite(id);
        expect(await restarted.ingest(owner, invite), isFalse);
        expect(await restarted.pendingInvites(), isEmpty);
        expect(await restarted.adopt(id), isFalse);
        await service.grant(id, peer, CloudDocumentRole.editor);
        final newInvite = sent.removeLast().json;
        expect(await restarted.ingest(owner, newInvite), isTrue);
        expect(await restarted.ingest(owner, revoke), isFalse);
        expect(await restarted.pendingInvites(), hasLength(1));
        expect(await restarted.adopt(id), isTrue);
        expect((await restarted.listDocuments()).single.currentEpoch, 3);
        expect(
          (await restarted.listDocuments()).single.localRole,
          CloudDocumentRole.editor,
        );
      },
    );
  }

  test('adoption cannot commit across a concurrent withdrawal', () async {
    final ownerStorage = FakeHvContainer().storage();
    final recipientStorage = FakeHvContainer().storage();
    await ownerStorage.open(password: 'pw', createIfMissing: true);
    await recipientStorage.open(password: 'pw', createIfMissing: true);
    final owner = _id(1), peer = _id(2);
    final envelopes = CloudDocumentEnvelopeService(
      LoopbackMailboxCrypto(senderForOpen: owner),
    );
    final sent = <({NodeId peer, String documentId, String json})>[];
    final ownerService = _service(
      self: owner,
      store: CloudDocumentStore(ownerStorage),
      envelopes: envelopes,
      sent: sent,
      signer: _Signer(owner, 1),
      random: Random(183),
    );
    final heldStore = _HeldAdoptionStore(recipientStorage);
    final first = _service(
      self: peer,
      store: heldStore,
      envelopes: envelopes,
      sent: [],
    );
    final second = _service(
      self: peer,
      store: CloudDocumentStore(recipientStorage),
      envelopes: envelopes,
      sent: [],
    );
    addTearDown(() async {
      if (!heldStore.release.isCompleted) heldStore.release.complete();
      await first.close();
      await second.close();
      await ownerService.close();
      await recipientStorage.close();
      await ownerStorage.close();
    });
    final id = (await ownerService.createDocument())!.documentId;
    await ownerService.grant(id, peer, CloudDocumentRole.editor);
    expect(await first.ingest(owner, sent.removeLast().json), isTrue);
    final adopting = first.adopt(id);
    await heldStore.entered.future.timeout(const Duration(seconds: 1));
    try {
      await ownerService.revoke(id, peer);
      expect(await second.ingest(owner, sent.removeLast().json), isTrue);
    } finally {
      heldStore.release.complete();
    }
    expect(await adopting, isFalse);
    expect(await heldStore.load(id), isNull);
    expect((await heldStore.loadPendingInvite(id))!.withdrawn, isTrue);
  });

  test(
    'adopted invitation remains hidden if post-commit cleanup fails',
    () async {
      final ownerStorage = FakeHvContainer().storage();
      final recipientStorage = FakeHvContainer().storage();
      await ownerStorage.open(password: 'pw', createIfMissing: true);
      await recipientStorage.open(password: 'pw', createIfMissing: true);
      final owner = _id(1), peer = _id(2);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final sent = <({NodeId peer, String documentId, String json})>[];
      final ownerService = _service(
        self: owner,
        store: CloudDocumentStore(ownerStorage),
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(184),
      );
      final store = _RefusedInviteCleanupStore(recipientStorage);
      final recipient = _service(
        self: peer,
        store: store,
        envelopes: envelopes,
        sent: [],
      );
      addTearDown(() async {
        await recipient.close();
        await ownerService.close();
        await recipientStorage.close();
        await ownerStorage.close();
      });
      final id = (await ownerService.createDocument())!.documentId;
      await ownerService.grant(id, peer, CloudDocumentRole.viewer);
      expect(await recipient.ingest(owner, sent.single.json), isTrue);
      expect(await recipient.adopt(id), isTrue);
      expect(await store.loadPendingInvite(id), isNotNull);
      expect(await recipient.pendingInvites(), isEmpty);
      expect(
        (await recipient.listDocuments()).single.localRole,
        CloudDocumentRole.viewer,
      );
    },
  );

  test(
    'unadmitted invite and later edit converge after storage restart',
    () async {
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final store = CloudDocumentStore(storage);
      final owner = _id(1), editor = _id(2);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final sent = <({NodeId peer, String documentId, String json})>[];
      final first = _service(
        self: owner,
        store: store,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(171),
        frameSender: (_, _, _) async => throw StateError('queue full'),
      );
      final id = (await first.createDocument())!.documentId;
      expect(
        (await first.grant(
          id,
          editor,
          CloudDocumentRole.editor,
        ))!.failedRecipients,
        [editor],
      );
      final result = await first.appendRichTextEdits(id, [
        CloudRichTextEdit.insert(afterAtomId: null, text: 'while queued'),
      ]);
      expect(result!.failedRecipients, [editor]);
      final before = (await store.load(id))!;
      expect(before.pendingPublications, {
        editor.hex: CloudDocumentFrameKind.invite,
      });
      before.wipeLocalEpochKeys();
      await first.close();
      await storage.close();

      final reopened = container.storage();
      await reopened.open(password: 'pw');
      final reopenedStore = CloudDocumentStore(reopened);
      final restarted = _service(
        self: owner,
        store: reopenedStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
      );
      final recipientStorage = FakeHvContainer().storage();
      await recipientStorage.open(password: 'pw', createIfMissing: true);
      final recipient = _service(
        self: editor,
        store: CloudDocumentStore(recipientStorage),
        envelopes: envelopes,
        sent: [],
      );
      addTearDown(() async {
        await restarted.close();
        await recipient.close();
        await reopened.close();
        await recipientStorage.close();
      });
      await restarted.retryPendingPublications();
      expect(sent.map((row) => CloudDocumentFrame.decode(row.json)!.kind), [
        CloudDocumentFrameKind.invite,
        CloudDocumentFrameKind.snapshot,
      ]);
      expect(await recipient.ingest(owner, sent.first.json), isTrue);
      expect(await recipient.adopt(id), isTrue);
      expect((await recipient.loadRichText(id))!.snapshot.text, 'while queued');
      final after = (await reopenedStore.load(id))!;
      expect(after.pendingPublications, isEmpty);
      after.wipeLocalEpochKeys();
      await restarted.retryPendingPublications();
      expect(
        sent,
        hasLength(2),
        reason: 'no repeat once queue admission is recorded',
      );
    },
  );

  test(
    'scheduled publication recovery runs after refusal and stops on close',
    () {
      fakeAsync((clock) {
        final storage = FakeHvContainer().storage();
        final owner = _id(1), peer = _id(2);
        final sent = <({NodeId peer, String documentId, String json})>[];
        var refused = true;
        var attempts = 0;
        final service = _service(
          self: owner,
          store: CloudDocumentStore(storage),
          envelopes: CloudDocumentEnvelopeService(
            LoopbackMailboxCrypto(senderForOpen: owner),
          ),
          sent: sent,
          signer: _Signer(owner, 1),
          random: Random(175),
          frameSender: (peer, id, json) async {
            attempts++;
            if (refused) throw StateError('queue full');
            sent.add((peer: peer, documentId: id, json: json));
          },
        );
        unawaited(storage.open(password: 'pw', createIfMissing: true));
        clock.flushMicrotasks();
        String? id;
        unawaited(
          service.createDocument().then((result) => id = result!.documentId),
        );
        clock.flushMicrotasks();
        expect(id, isNotNull);
        unawaited(service.grant(id!, peer, CloudDocumentRole.editor));
        clock.flushMicrotasks();
        expect(attempts, 1);
        service.startPublicationRetry();
        clock.flushMicrotasks();
        expect(attempts, 2);
        refused = false;
        clock.elapse(const Duration(minutes: 1));
        expect(attempts, 4);
        expect(sent, hasLength(2));
        clock.elapse(const Duration(minutes: 2));
        expect(
          attempts,
          4,
          reason: 'settled intent is not periodically rebroadcast',
        );
        unawaited(service.close());
        clock.flushMicrotasks();
        clock.elapse(const Duration(minutes: 2));
        expect(clock.periodicTimerCount, 0);
        unawaited(storage.close());
        clock.flushMicrotasks();
      });
    },
  );

  test(
    'lost invite receipt cannot hide later edits from an adopted replica',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final recipientStorage = FakeHvContainer().storage();
      await recipientStorage.open(password: 'pw', createIfMissing: true);
      final owner = _id(1), peer = _id(2);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final sent = <({NodeId peer, String documentId, String json})>[];
      final service = _service(
        self: owner,
        store: CloudDocumentStore(storage),
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(174),
      );
      final recipient = _service(
        self: peer,
        store: CloudDocumentStore(recipientStorage),
        envelopes: envelopes,
        sent: [],
      );
      addTearDown(() async {
        await service.close();
        await recipient.close();
        await storage.close();
        await recipientStorage.close();
      });
      final id = (await service.createDocument())!.documentId;
      await service.grant(id, peer, CloudDocumentRole.editor);
      expect(await recipient.ingest(owner, sent.single.json), isTrue);
      expect(await recipient.adopt(id), isTrue);
      // The admitted invite was delivered, but its local receipt is missing.
      await storage.putSetting('cloud.document.v1.$id.published', '');
      sent.clear();
      expect(
        (await service.appendRichTextEdits(id, [
          CloudRichTextEdit.insert(afterAtomId: null, text: 'after adopt'),
        ]))!.fullyQueued,
        isTrue,
      );
      expect(sent.map((row) => CloudDocumentFrame.decode(row.json)!.kind), [
        CloudDocumentFrameKind.invite,
        CloudDocumentFrameKind.snapshot,
      ]);
      expect(await recipient.ingest(owner, sent.first.json), isFalse);
      expect(await recipient.ingest(owner, sent.last.json), isTrue);
      expect((await recipient.loadRichText(id))!.snapshot.text, 'after adopt');
    },
  );

  test(
    'only unadmitted recipients are retried and withdrawal replaces stale intent',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final store = CloudDocumentStore(storage);
      final owner = _id(1), first = _id(2), second = _id(3);
      final sent = <({NodeId peer, String documentId, String json})>[];
      var rejectSecond = false;
      final service = _service(
        self: owner,
        store: store,
        envelopes: CloudDocumentEnvelopeService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(172),
        frameSender: (peer, id, json) async {
          if (peer == second && rejectSecond) throw StateError('queue full');
          sent.add((peer: peer, documentId: id, json: json));
        },
      );
      addTearDown(() async {
        await service.close();
        await storage.close();
      });
      final id = (await service.createDocument())!.documentId;
      expect(
        (await service.grant(id, first, CloudDocumentRole.editor))!.fullyQueued,
        isTrue,
      );
      expect(
        (await service.grant(
          id,
          second,
          CloudDocumentRole.viewer,
        ))!.fullyQueued,
        isTrue,
      );
      sent.clear();
      rejectSecond = true;
      final mutation = await service.appendRichTextEdits(id, [
        CloudRichTextEdit.insert(afterAtomId: null, text: 'fixture'),
      ]);
      expect(mutation!.failedRecipients, [second]);
      expect(sent.map((row) => row.peer), [first]);
      rejectSecond = false;
      sent.clear();
      await service.retryPendingPublications();
      expect(sent.map((row) => row.peer), [second]);
      expect(
        CloudDocumentFrame.decode(sent.single.json)!.kind,
        CloudDocumentFrameKind.delta,
      );
      rejectSecond = true;
      await service.appendRichTextEdits(id, [
        CloudRichTextEdit.insert(afterAtomId: null, text: 'new'),
      ]);
      expect((await service.revoke(id, second))!.failedRecipients, [second]);
      rejectSecond = false;
      sent.clear();
      await service.retryPendingPublications();
      expect(sent.map((row) => row.peer), [second]);
      final notice = CloudDocumentFrame.decode(sent.single.json)!;
      expect(notice.controls.last.op, CloudDocumentControlOp.revoke);
      expect(notice.controls.last.target, second);
      expect(
        notice.operations.every(
          (op) => op.membershipEpoch < notice.controls.last.nextEpoch,
        ),
        isTrue,
      );
      sent.clear();
      await service.retryPendingPublications();
      expect(sent, isEmpty);
    },
  );

  test(
    'withdrawal retries the exact committed cut after later edits, compaction and restart',
    () async {
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final recipientStorage = FakeHvContainer().storage();
      await recipientStorage.open(password: 'pw', createIfMissing: true);
      final store = CloudDocumentStore(storage);
      final owner = _id(1), peer = _id(2);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final sent = <({NodeId peer, String documentId, String json})>[];
      final attempts = <String>[];
      var refuse = false;
      final service = _service(
        self: owner,
        store: store,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(191),
        frameSender: (peer, id, json) async {
          attempts.add(json);
          if (refuse) throw StateError('queue full');
          sent.add((peer: peer, documentId: id, json: json));
        },
      );
      final recipient = _service(
        self: peer,
        store: CloudDocumentStore(recipientStorage),
        envelopes: envelopes,
        sent: [],
      );
      addTearDown(() async {
        await recipient.close();
        await recipientStorage.close();
      });
      final id = (await service.createDocument())!.documentId;
      await service.grant(id, peer, CloudDocumentRole.viewer);
      expect(await recipient.ingest(owner, sent.removeLast().json), isTrue);
      expect(await recipient.adopt(id), isTrue);
      refuse = true;
      attempts.clear();
      final revoked = await service.revoke(id, peer);
      expect(revoked!.failedRecipients, [peer]);
      final cut = attempts.single;
      final held = (await store.load(id))!;
      expect(held.pendingPublications, isEmpty);
      expect(
        held.pendingRevocations[peer.hex],
        CloudDocumentStore.revocationDigest(cut),
      );
      expect(await store.loadRevocationNotice(held, peer.hex), cut);
      held.wipeLocalEpochKeys();
      final fileId =
          'cloud.document.revocation.v1.${CloudDocumentStore.revocationDigest('$id:${peer.hex}')}';
      expect(await storage.hasFile(fileId), isTrue);
      await service.appendRichTextEdits(id, [
        CloudRichTextEdit.insert(afterAtomId: null, text: 'after removal'),
      ]);
      expect(await service.rotateEpoch(id), isNotNull);
      expect((await service.compactDocument(id))!.generation, 1);
      expect(attempts, isNotEmpty);
      expect(attempts.every((json) => json == cut), isTrue);
      await service.close();
      await storage.close();
      final reopened = container.storage();
      await reopened.open(password: 'pw');
      final reopenedStore = CloudDocumentStore(reopened);
      final restarted = _service(
        self: owner,
        store: reopenedStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
      );
      addTearDown(() async {
        await restarted.close();
        await reopened.close();
      });
      sent.clear();
      await restarted.retryPendingPublications();
      expect(sent.single.json, cut);
      expect(await recipient.ingest(owner, cut), isTrue);
      expect((await recipient.listDocuments()).single.localRole, isNull);
      expect(
        (await recipient.loadRichText(id))!.snapshot.text,
        isNot(contains('after removal')),
      );
      final settled = (await reopenedStore.load(id))!;
      expect(settled.pendingRevocations, isEmpty);
      settled.wipeLocalEpochKeys();
      sent.clear();
      await restarted.retryPendingPublications();
      expect(sent, isEmpty);
      // Keep the immutable archive while its raw committed generation refers
      // to it. The following generation removes the confirmed reference.
      expect(await reopened.hasFile(fileId), isTrue);
      expect(await restarted.rotateEpoch(id), isNotNull);
      expect(await reopened.hasFile(fileId), isFalse);
    },
  );

  test(
    'a regrant supersedes an unadmitted withdrawal without sending it later',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final store = CloudDocumentStore(storage);
      final owner = _id(1), peer = _id(2);
      final sent = <({NodeId peer, String documentId, String json})>[];
      var refuse = false;
      final service = _service(
        self: owner,
        store: store,
        envelopes: CloudDocumentEnvelopeService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(192),
        frameSender: (peer, id, json) async {
          if (refuse) throw StateError('queue full');
          sent.add((peer: peer, documentId: id, json: json));
        },
      );
      addTearDown(() async {
        await service.close();
        await storage.close();
      });
      final id = (await service.createDocument())!.documentId;
      await service.grant(id, peer, CloudDocumentRole.viewer);
      refuse = true;
      expect((await service.revoke(id, peer))!.failedRecipients, [peer]);
      final fileId =
          'cloud.document.revocation.v1.${CloudDocumentStore.revocationDigest('$id:${peer.hex}')}';
      expect(await storage.hasFile(fileId), isTrue);
      refuse = false;
      sent.clear();
      // Unreadable or replaced archive bytes are not valid admission. Never
      // regenerate a current-state message for this former member.
      await storage.storeFile(fileId, Uint8List.fromList([0xff]));
      await service.retryPendingPublications();
      expect(sent, isEmpty);
      final retained = (await store.load(id))!;
      expect(retained.pendingRevocations.keys, [peer.hex]);
      retained.wipeLocalEpochKeys();
      expect(
        (await service.grant(id, peer, CloudDocumentRole.editor))!.fullyQueued,
        isTrue,
      );
      expect(
        CloudDocumentFrame.decode(sent.single.json)!.kind,
        CloudDocumentFrameKind.invite,
      );
      expect(await storage.hasFile(fileId), isFalse);
      final loaded = (await store.load(id))!;
      expect(loaded.pendingRevocations, isEmpty);
      loaded.wipeLocalEpochKeys();
      sent.clear();
      await service.retryPendingPublications();
      expect(sent, isEmpty);
    },
  );

  test(
    'withdrawal archive refusal cannot publish an incomplete ACL mutation',
    () async {
      final storage = _PublicationFaultStorage(FakeHvContainer());
      await storage.open(password: 'pw', createIfMissing: true);
      final store = CloudDocumentStore(storage);
      final owner = _id(1), peer = _id(2);
      final sent = <({NodeId peer, String documentId, String json})>[];
      final service = _service(
        self: owner,
        store: store,
        envelopes: CloudDocumentEnvelopeService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(193),
      );
      addTearDown(() async {
        await service.close();
        await storage.close();
      });
      final id = (await service.createDocument())!.documentId;
      await service.grant(id, peer, CloudDocumentRole.viewer);
      final fileId =
          'cloud.document.revocation.v1.${CloudDocumentStore.revocationDigest('$id:${peer.hex}')}';
      sent.clear();
      storage.refuseArchive = true;
      expect(await service.revoke(id, peer), isNull);
      expect(
        (await service.listDocuments()).single.members[peer.hex],
        CloudDocumentRole.viewer,
      );
      expect(await storage.hasFile(fileId), isFalse);
      expect(sent, isEmpty);
      storage.refuseArchive = false;
      storage.refuseSetting = 'cloud.document.v1.$id.active';
      expect(await service.revoke(id, peer), isNull);
      expect(
        (await service.listDocuments()).single.members[peer.hex],
        CloudDocumentRole.viewer,
      );
      expect(await storage.hasFile(fileId), isFalse);
      storage.refuseSetting = null;
      expect((await service.revoke(id, peer))!.fullyQueued, isTrue);
      expect(sent, hasLength(1));
    },
  );

  test(
    'failed index publication after ACL commit preserves the withdrawal and its result',
    () async {
      final storage = _PublicationFaultStorage(FakeHvContainer());
      await storage.open(password: 'pw', createIfMissing: true);
      final store = CloudDocumentStore(storage);
      final owner = _id(1), peer = _id(2);
      final sent = <({NodeId peer, String documentId, String json})>[];
      var refuse = false;
      final service = _service(
        self: owner,
        store: store,
        envelopes: CloudDocumentEnvelopeService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(194),
        frameSender: (peer, id, json) async {
          if (refuse) throw StateError('queue full');
          sent.add((peer: peer, documentId: id, json: json));
        },
      );
      addTearDown(() async {
        await service.close();
        await storage.close();
      });
      final id = (await service.createDocument())!.documentId;
      await service.grant(id, peer, CloudDocumentRole.viewer);
      storage.refuseSetting = 'cloud.documents.index.v1.active';
      refuse = true;
      final result = await service.revoke(id, peer);
      expect(result, isNotNull);
      expect(result!.failedRecipients, [peer]);
      expect(
        (await service.listDocuments()).single.members.containsKey(peer.hex),
        isFalse,
      );
      final pending = (await store.load(id))!;
      expect(pending.pendingRevocations.keys, [peer.hex]);
      final cut = await store.loadRevocationNotice(pending, peer.hex);
      pending.wipeLocalEpochKeys();
      storage.refuseSetting = null;
      refuse = false;
      sent.clear();
      await service.retryPendingPublications();
      expect(sent.single.json, cut);
      expect(await service.rotateEpoch(id), isNotNull);
      expect(await storage.getSetting('cloud.documents.pending.v1'), isEmpty);
    },
  );

  test(
    'unadmitted root transition cannot be skipped by another compaction',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final store = CloudDocumentStore(storage);
      final owner = _id(1), peer = _id(2);
      final sent = <({NodeId peer, String documentId, String json})>[];
      var refuse = false;
      final service = _service(
        self: owner,
        store: store,
        envelopes: CloudDocumentEnvelopeService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(173),
        frameSender: (peer, id, json) async {
          if (refuse) throw StateError('queue full');
          sent.add((peer: peer, documentId: id, json: json));
        },
      );
      addTearDown(() async {
        await service.close();
        await storage.close();
      });
      final id = (await service.createDocument())!.documentId;
      await service.grant(id, peer, CloudDocumentRole.viewer);
      refuse = true;
      final compacted = await service.compactDocument(id);
      expect(compacted!.generation, 1);
      expect(compacted.failedRecipients, [peer]);
      expect(await service.compactDocument(id), isNull);
      expect(await service.requestQuiescence(id, ignoreThreshold: true), isFalse);
      expect(service.quiescenceStatus(id), isNull);
      await service.appendRichTextEdits(id, [
        CloudRichTextEdit.insert(afterAtomId: null, text: 'after transition'),
      ]);
      refuse = false;
      sent.clear();
      await service.retryPendingPublications();
      final frame = CloudDocumentFrame.decode(sent.single.json)!;
      expect(frame.root.generation, 1);
      expect(frame.kind, CloudDocumentFrameKind.snapshot);
      final next = await service.compactDocument(id);
      expect(next!.generation, 2);
    },
  );

  test('concurrent document service instances cannot replace newer edits', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final firstStore = _HeldDocumentStore(storage);
    final secondStore = CloudDocumentStore(storage);
    final owner = _id(1), peerA = _id(2), peerB = _id(3);
    final envelopes = CloudDocumentEnvelopeService(LoopbackMailboxCrypto(senderForOpen: owner));
    final sent = <({NodeId peer, String documentId, String json})>[];
    final first = _service(self: owner, store: firstStore, envelopes: envelopes,
        sent: sent, signer: _Signer(owner, 1), acceptedContact: (_) async => true,
        random: Random(61));
    final second = _service(self: owner, store: secondStore, envelopes: envelopes,
        sent: sent, signer: _Signer(owner, 1), acceptedContact: (_) async => true,
        random: Random(62));
    addTearDown(() async { await first.close(); await second.close(); await storage.close(); });
    final id = (await first.createDocument())!.documentId;
    firstStore.hold = true;
    final stale = first.grant(id, peerA, CloudDocumentRole.editor);
    try {
      await firstStore.entered.future;
      expect(await second.grant(id, peerB, CloudDocumentRole.editor), isNotNull);
    } finally {
      firstStore.release.complete();
    }
    expect(await stale, isNull);
    var view = (await second.listDocuments()).single;
    expect(view.members.keys, contains(peerB.hex));
    expect(view.members.keys, isNot(contains(peerA.hex)));
    expect(await first.grant(id, peerA, CloudDocumentRole.editor), isNotNull);
    view = (await second.listDocuments()).single;
    expect(view.members.keys, containsAll([peerA.hex, peerB.hex]));
  });

  test('close joins an admitted document write and refuses further mutations', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final store = _HeldCommitStore(storage);
    final owner = _id(1);
    final service = _service(self: owner, store: store,
        envelopes: CloudDocumentEnvelopeService(LoopbackMailboxCrypto(senderForOpen: owner)),
        sent: [], signer: _Signer(owner, 1), random: Random(63));
    addTearDown(() async { await service.close(); await storage.close(); });
    final editing = service.createDocument();
    await store.entered.future;
    var closed = false;
    final closing = service.close().then((_) => closed = true);
    try {
      await Future<void>.delayed(Duration.zero);
      expect(closed, isFalse);
      expect(service.canMutate, isFalse);
      await expectLater(service.createDocument(), throwsStateError);
    } finally {
      store.release.complete();
      await closing;
    }
    final result = await editing;
    expect(result, isNotNull);
    expect(await store.listDocumentIds(), [result!.documentId]);
    expect(await service.loadRichText(result.documentId), isNull);
  });

  test('retirement discards an edit still reading its source snapshot', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final store = _HeldDocumentStore(storage);
    final owner = _id(1), peer = _id(2);
    final service = _service(self: owner, store: store,
      envelopes: CloudDocumentEnvelopeService(LoopbackMailboxCrypto(senderForOpen: owner)),
      sent: [], signer: _Signer(owner, 1), random: Random(65),
      acceptedContact: (_) async => true);
    addTearDown(() async { await service.close(); await storage.close(); });
    final id = (await service.createDocument())!.documentId;
    final before = (await store.load(id))!.storageRevision;
    store.hold = true;
    final pending = service.grant(id, peer, CloudDocumentRole.editor);
    await store.entered.future;
    try {
      await service.close().timeout(const Duration(milliseconds: 350));
    } finally {
      store.release.complete();
    }
    expect(await pending, isNull);
    final after = (await store.load(id))!;
    expect(after.storageRevision, before);
    expect(after.controls, isEmpty);
    after.wipeLocalEpochKeys();
  });

  test('a freeze left by a previous root cannot block current editing', () async {
    final fixture = await _fixture();
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final store = CloudDocumentStore(storage);
    await store.save(fixture.bundle);
    final id = fixture.bundle.root.documentId.hex;
    await store.saveQuiescenceFreeze(CloudDocumentQuiescenceFreezeRecord(
      documentId: id, rootHash: _hash(80), stateHash: _hash(81), roundId: _hash(82),
      expiresAtMs: 999999,
    ));
    final service = _service(self: fixture.editor, store: store,
        envelopes: fixture.envelopeService, sent: [],
        signer: _Signer(fixture.editor, 2), random: Random(66));
    addTearDown(() async { await service.close(); await storage.close(); });
    final result = await service.appendRichTextEdits(id, [
      CloudRichTextEdit.insert(afterAtomId: null, text: 'fixture'),
    ]);
    expect(result, isNotNull);
    expect(await store.loadQuiescenceFreeze(id), isNull);
    expect((await service.loadRichText(id))!.snapshot.text, 'fixture');
  });

  test('retirement releases network waits and rejects queued edits', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final store = CloudDocumentStore(storage);
    final owner = _id(1), peer = _id(2);
    final entered = Completer<void>(), release = Completer<void>();
    final service = _service(self: owner, store: store,
      envelopes: CloudDocumentEnvelopeService(LoopbackMailboxCrypto(senderForOpen: owner)),
      sent: [], signer: _Signer(owner, 1), random: Random(64),
      acceptedContact: (_) async => true,
      frameSender: (_, _, _) async { entered.complete(); await release.future; },
    );
    addTearDown(() async { await service.close(); await storage.close(); });
    final id = (await service.createDocument())!.documentId;
    final granting = service.grant(id, peer, CloudDocumentRole.editor);
    await entered.future;
    final queued = expectLater(service.createDocument(), throwsStateError);
    try {
      await service.close().timeout(const Duration(milliseconds: 350));
      await queued.timeout(const Duration(milliseconds: 350));
      final result = await granting.timeout(const Duration(milliseconds: 350));
      expect(result, isNotNull);
      expect(result!.failedRecipients, [peer]);
      expect(await store.listDocumentIds(), [id]);
    } finally {
      release.complete();
    }
  });

  test('recovered document is read-only and cannot be mutated', () async {
    final owner = _id(1);
    final peer = _id(2);
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final store = CloudDocumentStore(storage);
    final sent = <({NodeId peer, String documentId, String json})>[];
    final service = _service(
      self: owner, store: store,
      envelopes: CloudDocumentEnvelopeService(LoopbackMailboxCrypto(senderForOpen: owner)),
      sent: sent, signer: _Signer(owner, 1), acceptedContact: (_) async => true,
      random: Random(73),
    );
    addTearDown(() async { await service.close(); await storage.close(); });
    final created = (await service.createDocument())!;
    final id = created.documentId;
    expect(await service.grant(id, peer, CloudDocumentRole.editor), isNotNull);
    final key = 'cloud.document.v1.$id';
    final active = (await storage.getSetting('$key.active'))!;
    final previous = active == 'a' ? 'b' : 'a';
    final bytes = await storage.loadFile('$key.$previous');
    await storage.storeFile('$key.$active', Uint8List.fromList([0xff]));
    final view = (await service.loadRichText(id))!;
    expect(view.recovered, isTrue);
    expect(view.canEdit, isFalse);
    expect((await service.listDocuments()).single.recovered, isTrue);
    final sentBefore = sent.length;
    await expectLater(service.grant(id, peer, CloudDocumentRole.viewer),
        throwsA(isA<CloudDocumentMetadataUnreadable>()));
    expect(sent.length, sentBefore);
    expect(await storage.loadFile('$key.$previous'), bytes);
  });

  test(
    'owner creates, invites, rotates roles and revokes with closed frontier',
    () async {
      final owner = _id(1);
      final editor = _id(2);
      final stranger = _id(9);
      final envelopeService = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final ownerStore = await _openStore(FakeHvContainer());
      final receiverStore = await _openStore(FakeHvContainer());
      final sent = <({NodeId peer, String documentId, String json})>[];
      final ownerService = _service(
        self: owner,
        store: ownerStore,
        envelopes: envelopeService,
        sent: sent,
        signer: _Signer(owner, 1),
        acceptedContact: (peer) async => peer == editor,
        random: Random(41),
      );
      final receiver = _service(
        self: editor,
        store: receiverStore,
        envelopes: envelopeService,
        sent: sent,
      );

      final created = await ownerService.createDocument();
      expect(created, isNotNull);
      final documentId = created!.documentId;
      expect((await ownerService.listDocuments()).single.currentEpoch, 0);
      expect(
        await ownerService.grant(
          documentId,
          stranger,
          CloudDocumentRole.editor,
        ),
        isNull,
        reason: 'only an accepted contact can be granted from this surface',
      );

      final granted = await ownerService.grant(
        documentId,
        editor,
        CloudDocumentRole.editor,
      );
      expect(granted, isNotNull);
      expect(granted!.fullyQueued, isTrue);
      expect(sent, hasLength(1));
      var frame = CloudDocumentFrame.decode(sent.removeLast().json)!;
      expect(frame.kind, CloudDocumentFrameKind.invite);
      expect(await receiver.ingest(owner, frame.encode()), isTrue);
      expect(await receiver.adopt(documentId), isTrue);
      expect(
        (await receiver.listDocuments()).single.localRole,
        CloudDocumentRole.editor,
      );

      // Plant one valid editor operation so the next ACL mutation must close
      // the old epoch with its exact signed author frontier.
      final ownerBundle = (await ownerStore.load(documentId))!;
      try {
        final unsigned = CloudDocumentOperation(
          documentId: ownerBundle.root.documentId,
          membershipEpoch: 1,
          author: editor,
          seq: 0,
          prevAuthorHash: '',
          operationId: _hash(70),
          parentOperationIds: const [],
          opType: 'text.insert',
          payloadHash: _hash(0),
          createdAtMs: 2000,
          authorPubKey: _bytes(2, 32),
          signature: _bytes(2, 64),
        );
        final sealed = await _sealedOperation(
          unsigned: unsigned,
          key: ownerBundle.localEpochKeys[1]!,
        );
        await ownerStore.save(
          CloudDocumentStoredBundle(
            root: ownerBundle.root,
            controls: ownerBundle.controls,
            operations: [...ownerBundle.operations, sealed.operation],
            envelopes: ownerBundle.envelopes,
            localEpochKeys: ownerBundle.localEpochKeys,
            payloads: [...ownerBundle.payloads, sealed.payload],
          ),
        );
      } finally {
        ownerBundle.wipeLocalEpochKeys();
      }

      final roleChanged = await ownerService.setRole(
        documentId,
        editor,
        CloudDocumentRole.viewer,
      );
      expect(roleChanged?.fullyQueued, isTrue);
      frame = CloudDocumentFrame.decode(sent.removeLast().json)!;
      expect(frame.kind, CloudDocumentFrameKind.snapshot);
      expect(
        frame.controls.last.closedEpochFrontier[editor.hex]?.hash,
        frame.operations
            .singleWhere((operation) => operation.author == editor)
            .recordHash,
      );
      // The same frame, delivered by someone who is not in the current epoch,
      // must be refused: membership decides WHO may push state at this replica,
      // and nothing downstream re-checks the sender.
      expect(
        await receiver.ingest(_id(200), frame.encode()),
        isFalse,
        reason: 'a non-member must not be able to push a document frame',
      );
      expect(await receiver.ingest(owner, frame.encode()), isTrue);
      var view = (await receiver.listDocuments()).single;
      expect(view.currentEpoch, 2);
      expect(view.localRole, CloudDocumentRole.viewer);
      expect(
        await ownerService.setRole(
          documentId,
          editor,
          CloudDocumentRole.viewer,
        ),
        isNull,
        reason: 'a no-op role change must not rotate the epoch',
      );

      final rotated = await ownerService.rotateEpoch(documentId);
      expect(rotated?.fullyQueued, isTrue);
      frame = CloudDocumentFrame.decode(sent.removeLast().json)!;
      expect(await receiver.ingest(owner, frame.encode()), isTrue);
      expect((await receiver.listDocuments()).single.currentEpoch, 3);

      final revoked = await ownerService.revoke(documentId, editor);
      expect(revoked?.fullyQueued, isTrue);
      frame = CloudDocumentFrame.decode(sent.removeLast().json)!;
      expect(await receiver.ingest(owner, frame.encode()), isTrue);
      view = (await receiver.listDocuments()).single;
      expect(view.currentEpoch, 4);
      expect(view.localRole, isNull);
      expect(view.members.keys, [owner.hex]);

      final finalOwner = (await ownerStore.load(documentId))!;
      expect(finalOwner.localEpochKeys.keys, [0, 1, 2, 3, 4]);
      expect(
        finalOwner.envelopes.last.envelopeFor(editor),
        isNull,
        reason: 'the revoked peer must not receive the next epoch key',
      );
      finalOwner.wipeLocalEpochKeys();
    },
  );

  test('ACL persists locally when durable fanout cannot be queued', () async {
    final owner = _id(1);
    final editor = _id(2);
    final store = await _openStore(FakeHvContainer());
    final service = CloudDocumentReplicationService(
      localNodeId: owner,
      ourCertVersion: 0,
      store: store,
      envelopes: CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      ),
      sendFrame: (_, _, _) async => throw StateError('offline'),
      signer: _Signer(owner, 1),
      acceptedContact: (_) async => true,
      verifyRoot: (_) => true,
      verifyControl: (_) => true,
      verifyOperation: (_) => true,
      random: Random(42),
    );
    final created = await service.createDocument();
    final result = await service.grant(
      created!.documentId,
      editor,
      CloudDocumentRole.editor,
    );
    expect(result, isNotNull);
    expect(result!.failedRecipients, [editor]);
    final view = (await service.listDocuments()).single;
    expect(view.currentEpoch, 1);
    expect(view.members[editor.hex], CloudDocumentRole.editor);
  });

  test(
    'invite is inert, survives restart, and explicit adopt opens key',
    () async {
      final fixture = await _fixture();
      final senderContainer = FakeHvContainer();
      final receiverContainer = FakeHvContainer();
      final senderStorage = senderContainer.storage();
      await senderStorage.open(password: 'pw', createIfMissing: true);
      final senderStore = CloudDocumentStore(senderStorage);
      final receiverStorage = receiverContainer.storage();
      await receiverStorage.open(password: 'pw', createIfMissing: true);
      final receiverStore = CloudDocumentStore(receiverStorage);
      final sent = <({NodeId peer, String documentId, String json})>[];
      final ownerService = _service(
        self: fixture.owner,
        store: senderStore,
        envelopes: fixture.envelopeService,
        sent: sent,
      );
      await ownerService.sendInvite(fixture.editor, fixture.bundle);
      expect(sent, hasLength(1));

      final receiver = _service(
        self: fixture.editor,
        store: receiverStore,
        envelopes: fixture.envelopeService,
        sent: sent,
      );
      expect(await receiver.ingest(fixture.owner, sent.single.json), isTrue);
      final documentId = fixture.bundle.root.documentId.hex;
      expect(await receiverStore.load(documentId), isNull);
      expect(await receiverStore.listPendingInviteIds(), [documentId]);

      await receiverStorage.close();
      final restartedStorage = receiverContainer.storage();
      await restartedStorage.open(password: 'pw');
      final restartedStore = CloudDocumentStore(restartedStorage);
      final afterRestart = _service(
        self: fixture.editor,
        store: restartedStore,
        envelopes: fixture.envelopeService,
        sent: sent,
      );
      expect((await afterRestart.pendingInvites()).single.receivedAtMs, 9000);
      expect(await afterRestart.adopt(documentId), isTrue);
      final adopted = await restartedStore.load(documentId);
      expect(adopted, isNotNull);
      expect(adopted!.localEpochKeys[1], _bytes(31, 32));
      expect(await restartedStore.listPendingInviteIds(), isEmpty);
      adopted.wipeLocalEpochKeys();
    },
  );

  test(
    'stranger, tamper and invite replay cannot materialize a document',
    () async {
      final fixture = await _fixture();
      final container = FakeHvContainer();
      final store = await _openStore(container);
      final service = _service(
        self: fixture.editor,
        store: store,
        envelopes: fixture.envelopeService,
        sent: [],
      );
      final invite = CloudDocumentFrame(
        kind: CloudDocumentFrameKind.invite,
        root: fixture.bundle.root,
        controls: fixture.bundle.controls,
        operations: const [],
        envelopes: fixture.bundle.envelopes,
      );
      expect(await service.ingest(_id(9), invite.encode()), isFalse);
      expect(await store.listPendingInviteIds(), isEmpty);

      final tampered = CloudDocumentFrame(
        kind: CloudDocumentFrameKind.invite,
        root: fixture.bundle.root,
        controls: const [],
        operations: const [],
        envelopes: fixture.bundle.envelopes,
      );
      expect(await service.ingest(fixture.owner, tampered.encode()), isFalse);
      expect(await service.ingest(fixture.owner, invite.encode()), isTrue);
      expect(await service.adopt(fixture.bundle.root.documentId.hex), isTrue);
      expect(await service.ingest(fixture.owner, invite.encode()), isFalse);
    },
  );

  test('delta converges once and a revoked editor cannot append', () async {
    final fixture = await _fixture();
    final container = FakeHvContainer();
    final store = await _openStore(container);
    final service = _service(
      self: fixture.editor,
      store: store,
      envelopes: fixture.envelopeService,
      sent: [],
    );
    final invite = CloudDocumentFrame(
      kind: CloudDocumentFrameKind.invite,
      root: fixture.bundle.root,
      controls: fixture.bundle.controls,
      operations: const [],
      envelopes: fixture.bundle.envelopes,
    );
    await service.ingest(fixture.owner, invite.encode());
    await service.adopt(fixture.bundle.root.documentId.hex);

    final sealedEdit = await _sealedOperation(
      key: _bytes(31, 32),
      unsigned: CloudDocumentOperation(
        documentId: fixture.bundle.root.documentId,
        membershipEpoch: 1,
        author: fixture.editor,
        seq: 0,
        prevAuthorHash: '',
        operationId: _hash(70),
        parentOperationIds: const [],
        opType: 'insert',
        payloadHash: _hash(0),
        createdAtMs: 2000,
        authorPubKey: _bytes(2, 32),
        signature: _bytes(2, 64),
      ),
    );
    final edit = sealedEdit.operation;
    final delta = CloudDocumentFrame(
      kind: CloudDocumentFrameKind.delta,
      root: fixture.bundle.root,
      controls: fixture.bundle.controls,
      operations: [edit],
      envelopes: fixture.bundle.envelopes,
      payloads: [sealedEdit.payload],
    );
    expect(await service.ingest(fixture.owner, delta.encode()), isTrue);
    expect(await service.ingest(fixture.owner, delta.encode()), isTrue);
    expect(
      (await store.load(fixture.bundle.root.documentId.hex))!.operations,
      hasLength(1),
    );
    expect(
      await service.decryptOperation(
        fixture.bundle.root.documentId.hex,
        edit.operationId,
      ),
      _bytes(1, 12),
    );

    final unsignedGarbage = CloudDocumentOperation(
      documentId: fixture.bundle.root.documentId,
      membershipEpoch: 1,
      author: fixture.editor,
      seq: 1,
      prevAuthorHash: edit.recordHash,
      operationId: _hash(74),
      parentOperationIds: [edit.operationId],
      opType: 'insert',
      payloadHash: _hash(0),
      createdAtMs: 2500,
      authorPubKey: _bytes(2, 32),
      signature: _bytes(2, 64),
    );
    final sealedGarbage = await _sealedOperation(
      unsigned: unsignedGarbage,
      key: _bytes(31, 32),
    );
    final corruptPayload = CloudDocumentEncryptedPayload(
      documentId: sealedGarbage.payload.documentId,
      membershipEpoch: sealedGarbage.payload.membershipEpoch,
      operationId: sealedGarbage.payload.operationId,
      nonce: sealedGarbage.payload.nonce,
      cipherText: Uint8List.fromList(sealedGarbage.payload.cipherText)
        ..[0] ^= 1,
      mac: sealedGarbage.payload.mac,
    );
    final signedGarbage = unsignedGarbage.withPayloadHash(
      corruptPayload.payloadHash,
    );
    final garbageDelta = CloudDocumentFrame(
      kind: CloudDocumentFrameKind.delta,
      root: fixture.bundle.root,
      controls: fixture.bundle.controls,
      operations: [edit, signedGarbage],
      envelopes: fixture.bundle.envelopes,
      payloads: [sealedEdit.payload, corruptPayload],
    );
    expect(await service.ingest(fixture.owner, garbageDelta.encode()), isFalse);
    expect(
      (await store.load(fixture.bundle.root.documentId.hex))!.operations,
      hasLength(1),
    );

    final epoch2Key = _bytes(32, 32);
    final epoch2 = await fixture.envelopeService.sealEpoch(
      documentId: fixture.bundle.root.documentId,
      epoch: 2,
      epochKey: epoch2Key,
      recipients: [fixture.owner],
    );
    final revoke = CloudDocumentControlEntry(
      documentId: fixture.bundle.root.documentId,
      author: fixture.owner,
      seq: 1,
      prevControlHash: fixture.bundle.controls.single.recordHash,
      controlId: _hash(51),
      membershipEpoch: 1,
      nextEpoch: 2,
      op: CloudDocumentControlOp.revoke,
      target: fixture.editor,
      role: null,
      epochKeyCommitment: epoch2.keyCommitment,
      epochEnvelopeHash: epoch2.bundleHash,
      closedEpochFrontier: {
        fixture.editor.hex: CloudDocumentAuthorHead(
          seq: 0,
          hash: edit.recordHash,
        ),
      },
      createdAtMs: 3000,
      authorPubKey: _bytes(1, 32),
      signature: _bytes(1, 64),
    );
    final revoked = CloudDocumentFrame(
      kind: CloudDocumentFrameKind.snapshot,
      root: fixture.bundle.root,
      controls: [...fixture.bundle.controls, revoke],
      operations: [edit],
      envelopes: [...fixture.bundle.envelopes, epoch2],
      payloads: [sealedEdit.payload],
    );
    expect(await service.ingest(fixture.owner, revoked.encode()), isTrue);

    final sealedIllegal = await _sealedOperation(
      key: epoch2Key,
      unsigned: CloudDocumentOperation(
        documentId: fixture.bundle.root.documentId,
        membershipEpoch: 2,
        author: fixture.editor,
        seq: 1,
        prevAuthorHash: edit.recordHash,
        operationId: _hash(72),
        parentOperationIds: [_hash(70)],
        opType: 'insert',
        payloadHash: _hash(0),
        createdAtMs: 4000,
        authorPubKey: _bytes(2, 32),
        signature: _bytes(2, 64),
      ),
    );
    final illegal = sealedIllegal.operation;
    final attack = CloudDocumentFrame(
      kind: CloudDocumentFrameKind.delta,
      root: fixture.bundle.root,
      controls: revoked.controls,
      operations: [edit, illegal],
      envelopes: revoked.envelopes,
      payloads: [sealedEdit.payload, sealedIllegal.payload],
    );
    expect(await service.ingest(fixture.editor, attack.encode()), isFalse);
    expect(
      (await store.load(fixture.bundle.root.documentId.hex))!.operations,
      hasLength(1),
    );
  });

  test(
    'rich text checkpoint grants current state and delete preserves unseen edit',
    () async {
      final owner = _id(1);
      final editor = _id(2);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final ownerStore = await _openStore(FakeHvContainer());
      final editorStore = await _openStore(FakeHvContainer());
      final sent = <({NodeId peer, String documentId, String json})>[];
      final ownerService = _service(
        self: owner,
        store: ownerStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(91),
      );
      final editorService = _service(
        self: editor,
        store: editorStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(editor, 2),
        random: Random(92),
      );

      final documentId = (await ownerService.createDocument())!.documentId;
      var ownerState = (await ownerService.loadRichText(documentId))!;
      expect(ownerState.snapshot.text, isEmpty);
      expect(
        await ownerService.saveRichText(
          documentId,
          base: ownerState.snapshot,
          text: 'Hello world',
          styles: List.filled(11, const CloudRichTextStyle()),
        ),
        isNotNull,
      );
      ownerState = (await ownerService.loadRichText(documentId))!;
      expect(ownerState.snapshot.text, 'Hello world');
      expect(
        await ownerService.saveRichText(
          documentId,
          base: ownerState.snapshot,
          text: 'Hello veil',
          styles: List.filled(10, const CloudRichTextStyle(bold: true)),
        ),
        isNotNull,
      );
      ownerState = (await ownerService.loadRichText(documentId))!;
      expect(ownerState.snapshot.text, 'Hello veil');

      expect(
        await ownerService.grant(documentId, editor, CloudDocumentRole.editor),
        isNotNull,
      );
      final invite = CloudDocumentFrame.decode(sent.removeLast().json)!;
      expect(await editorService.ingest(owner, invite.encode()), isTrue);
      expect(await editorService.adopt(documentId), isTrue);
      var editorState = (await editorService.loadRichText(documentId))!;
      expect(editorState.snapshot.text, 'Hello veil');
      expect(editorState.snapshot.unavailableOperationIds, isNotEmpty);
      expect(editorState.snapshot.invalidOperationIds, isEmpty);
      ownerState = (await ownerService.loadRichText(documentId))!;

      sent.clear();
      expect(
        await ownerService.deleteRichTextDocument(
          documentId,
          parentOperationIds: ownerState.snapshot.headOperationIds,
        ),
        isNotNull,
      );
      final deleteFrame = CloudDocumentFrame.decode(sent.removeLast().json)!;
      expect(
        await editorService.saveRichText(
          documentId,
          base: editorState.snapshot,
          text: 'Hello veil remote',
          styles: List.filled(17, const CloudRichTextStyle(italic: true)),
        ),
        isNotNull,
      );
      final editFrame = CloudDocumentFrame.decode(sent.removeLast().json)!;

      expect(await ownerService.ingest(editor, editFrame.encode()), isTrue);
      expect(await editorService.ingest(owner, deleteFrame.encode()), isTrue);
      ownerState = (await ownerService.loadRichText(documentId))!;
      editorState = (await editorService.loadRichText(documentId))!;
      expect(ownerState.snapshot.text, ' remote');
      expect(editorState.snapshot.text, ownerState.snapshot.text);
      expect(ownerState.snapshot.hasConcurrentRecovery, isTrue);
      expect(editorState.snapshot.hasConcurrentRecovery, isTrue);
      expect(
        ownerState.snapshot.atoms.every((atom) => atom.style.italic),
        isTrue,
      );

      sent.clear();
      final compacted = await ownerService.compactDocument(documentId);
      expect(compacted, isNotNull);
      expect(
        compacted!.operationsAfter,
        2,
        reason: 'checkpoint + concurrent document-delete marker',
      );
      final compactFrame = CloudDocumentFrame.decode(sent.removeLast().json)!;
      expect(await editorService.ingest(owner, compactFrame.encode()), isTrue);
      ownerState = (await ownerService.loadRichText(documentId))!;
      editorState = (await editorService.loadRichText(documentId))!;
      expect(ownerState.snapshot.text, ' remote');
      expect(ownerState.snapshot.hasConcurrentRecovery, isTrue);
      expect(editorState.snapshot.text, ownerState.snapshot.text);
      expect(editorState.snapshot.hasConcurrentRecovery, isTrue);

      sent.clear();
      expect(
        await ownerService.setRole(
          documentId,
          editor,
          CloudDocumentRole.viewer,
        ),
        isNotNull,
      );
      final viewerFrame = CloudDocumentFrame.decode(sent.removeLast().json)!;
      expect(await editorService.ingest(owner, viewerFrame.encode()), isTrue);
      editorState = (await editorService.loadRichText(documentId))!;
      expect(editorState.canEdit, isFalse);
      expect(
        await editorService.saveRichText(
          documentId,
          base: editorState.snapshot,
          text: 'forbidden',
          styles: List.filled(9, const CloudRichTextStyle()),
        ),
        isNull,
      );
    },
  );

  test(
    'task document checkpoints on grant and concurrent fields converge',
    () async {
      final owner = _id(1);
      final editor = _id(2);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final ownerStore = await _openStore(FakeHvContainer());
      final editorStore = await _openStore(FakeHvContainer());
      final sent = <({NodeId peer, String documentId, String json})>[];
      final ownerService = _service(
        self: owner,
        store: ownerStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(101),
      );
      final editorService = _service(
        self: editor,
        store: editorStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(editor, 2),
        random: Random(102),
      );

      expect(
        await ownerService.createDocument(
          kind: CloudDocumentKind.calendar,
          codec: cloudTaskListCodecV1,
        ),
        isNull,
        reason: 'kind and codec must be an exact protocol pair',
      );
      final documentId = (await ownerService.createDocument(
        kind: CloudDocumentKind.taskList,
        codec: cloudTaskListCodecV1,
      ))!.documentId;
      final taskId = _hash(77);
      var ownerState = (await ownerService.loadCollection(documentId))!;
      expect(ownerState.tasks, isEmpty);
      expect(
        await ownerService.appendCollectionEdits(documentId, [
          CloudCollectionEdit.create(
            taskId,
            CloudTask(
              id: taskId,
              title: 'Initial',
              notes: '',
              completed: false,
              position: 0,
            ).toFields(),
          ),
        ], parentOperationIds: ownerState.snapshot.headOperationIds),
        isNotNull,
      );
      ownerState = (await ownerService.loadCollection(documentId))!;
      expect(ownerState.tasks.single.title, 'Initial');

      sent.clear();
      expect(
        await ownerService.grant(documentId, editor, CloudDocumentRole.editor),
        isNotNull,
      );
      final invite = CloudDocumentFrame.decode(sent.removeLast().json)!;
      expect(await editorService.ingest(owner, invite.encode()), isTrue);
      expect(await editorService.adopt(documentId), isTrue);
      var editorState = (await editorService.loadCollection(documentId))!;
      expect(editorState.tasks.single.title, 'Initial');
      expect(editorState.snapshot.unavailableOperationIds, isNotEmpty);
      expect(editorState.snapshot.invalidOperationIds, isEmpty);
      ownerState = (await ownerService.loadCollection(documentId))!;
      expect(
        editorState.snapshot.headOperationIds,
        ownerState.snapshot.headOperationIds,
      );

      sent.clear();
      expect(
        await ownerService.appendCollectionEdits(documentId, [
          CloudCollectionEdit.patch(taskId, {'title': 'Owner rename'}),
        ], parentOperationIds: ownerState.snapshot.headOperationIds),
        isNotNull,
      );
      final ownerFrame = CloudDocumentFrame.decode(sent.removeLast().json)!;
      expect(
        await editorService.appendCollectionEdits(documentId, [
          CloudCollectionEdit.patch(taskId, {'completed': true}),
        ], parentOperationIds: editorState.snapshot.headOperationIds),
        isNotNull,
      );
      final editorFrame = CloudDocumentFrame.decode(sent.removeLast().json)!;
      expect(await ownerService.ingest(editor, editorFrame.encode()), isTrue);
      expect(await editorService.ingest(owner, ownerFrame.encode()), isTrue);

      ownerState = (await ownerService.loadCollection(documentId))!;
      editorState = (await editorService.loadCollection(documentId))!;
      expect(ownerState.tasks.single.title, 'Owner rename');
      expect(ownerState.tasks.single.completed, isTrue);
      expect(editorState.tasks.single.title, ownerState.tasks.single.title);
      expect(editorState.tasks.single.completed, isTrue);
      expect(
        editorState.snapshot.headOperationIds,
        ownerState.snapshot.headOperationIds,
      );
    },
  );

  test('startup rediscovers idle compaction and retries a refused commit', () {
    fakeAsync((clock) {
      final storage = FakeHvContainer().storage();
      final store = _RefusedCompactionStore(storage);
      final owner = _id(1);
      final sent = <({NodeId peer, String documentId, String json})>[];
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      CloudDocumentReplicationService makeService(int threshold) => _service(
        self: owner,
        store: store,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(180),
        automaticCompactionEntries: threshold,
        automaticQuiescenceDelay: Duration.zero,
        now: () => DateTime.fromMillisecondsSinceEpoch(
          9000 + clock.elapsed.inMilliseconds,
        ),
        elapsed: () => clock.elapsed,
      );
      unawaited(storage.open(password: 'pw', createIfMissing: true));
      clock.flushMicrotasks();
      var service = makeService(0);
      late String id;
      unawaited(service.createDocument().then((r) => id = r!.documentId));
      clock.flushMicrotasks();
      unawaited(
        service.appendRichTextEdits(id, [
          CloudRichTextEdit.insert(afterAtomId: null, text: 'first'),
          CloudRichTextEdit.insert(afterAtomId: null, text: 'second'),
        ]),
      );
      clock.flushMicrotasks();
      late String before;
      unawaited(
        service.loadRichText(id).then((r) => before = r!.snapshot.text),
      );
      clock.flushMicrotasks();
      expect(before, isNotEmpty);
      late CloudDocumentStoredBundle stored;
      void read() {
        unawaited(
          store.load(id, requireCurrent: true).then((r) => stored = r!),
        );
        clock.flushMicrotasks();
      }

      read();
      expect(stored.operations, hasLength(2));
      expect(stored.publicationPeers, isEmpty);
      stored.wipeLocalEpochKeys();
      unawaited(service.close());
      clock.flushMicrotasks();

      // No unsent frames remain. Restart discovery must still schedule the
      // owner history which had not yet been compacted.
      service = makeService(2);
      store.refuseNextCompaction = true;
      errorJournal.clear();
      service.startPublicationRetry();
      clock.flushMicrotasks();
      clock.elapse(Duration.zero);
      clock.flushMicrotasks();
      expect(store.compactionAttempts, 1);
      expect(
        errorJournal.entries.map((e) => e.kind),
        contains('cloud-document-compaction'),
      );
      read();
      expect(stored.root.generation, 0);
      expect(stored.operations, hasLength(2));
      stored.wipeLocalEpochKeys();
      // A single transient write error must not permanently lose an idle
      // document's maintenance job. No rapid retry loop.
      clock.elapse(const Duration(seconds: 59));
      expect(store.compactionAttempts, 1);
      clock.elapse(const Duration(seconds: 1));
      clock.flushMicrotasks();
      expect(store.compactionAttempts, 2);
      read();
      expect(stored.root.generation, 1);
      expect(stored.operations, hasLength(1));
      stored.wipeLocalEpochKeys();
      late String after;
      unawaited(service.loadRichText(id).then((r) => after = r!.snapshot.text));
      clock.flushMicrotasks();
      expect(after, before);
      unawaited(service.close());
      clock.flushMicrotasks();
      clock.elapse(const Duration(minutes: 2));
      expect(store.compactionAttempts, 2);
      unawaited(storage.close());
      clock.flushMicrotasks();
      errorJournal.clear();
    });
  });

  test('automatic quiescence retries refused proposal admission', () {
    fakeAsync((clock) {
      final storage = FakeHvContainer().storage();
      final store = CloudDocumentStore(storage);
      final owner = _id(1), editor = _id(2);
      final sent = <({NodeId peer, String documentId, String json})>[];
      final proposalIds = <String?>[];
      var refused = true;
      final service = _service(
        self: owner,
        store: store,
        envelopes: CloudDocumentEnvelopeService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(179),
        automaticCompactionEntries: 2,
        automaticQuiescenceDelay: Duration.zero,
        now: () => DateTime.fromMillisecondsSinceEpoch(
          9000 + clock.elapsed.inMilliseconds,
        ),
        elapsed: () => clock.elapsed,
        frameSender: (peer, id, json) async {
          final frame = CloudDocumentFrame.decode(json)!;
          if (frame.kind == CloudDocumentFrameKind.quiescence) {
            proposalIds.add(frame.quiescenceId);
            if (refused) throw StateError('fixture proposal queue full');
          }
          sent.add((peer: peer, documentId: id, json: json));
        },
      );
      unawaited(storage.open(password: 'pw', createIfMissing: true));
      clock.flushMicrotasks();
      late String id;
      unawaited(service.createDocument().then((r) => id = r!.documentId));
      clock.flushMicrotasks();
      unawaited(service.grant(id, editor, CloudDocumentRole.editor));
      clock.flushMicrotasks();
      unawaited(
        service.appendRichTextEdits(id, [
          CloudRichTextEdit.insert(afterAtomId: null, text: 'one edit'),
        ]),
      );
      clock.flushMicrotasks();
      clock.elapse(Duration.zero);
      expect(proposalIds, hasLength(1));
      expect(service.quiescenceStatus(id)!.complete, isFalse);
      refused = false;
      clock.elapse(const Duration(seconds: 59));
      expect(proposalIds, hasLength(1));
      clock.elapse(const Duration(seconds: 1));
      expect(proposalIds, hasLength(2));
      expect(proposalIds.last, proposalIds.first);
      expect(
        sent.where(
          (row) =>
              CloudDocumentFrame.decode(row.json)!.kind ==
              CloudDocumentFrameKind.quiescence,
        ),
        hasLength(1),
      );
      expect(service.quiescenceStatus(id)!.complete, isFalse);
      clock.elapse(const Duration(minutes: 2));
      expect(
        proposalIds,
        hasLength(2),
        reason: 'an admitted proposal is the durable transport’s job',
      );
      refused = true;
      unawaited(service.requestQuiescence(id, ignoreThreshold: true));
      clock.flushMicrotasks();
      final failedRound = proposalIds.last;
      expect(failedRound, isNot(proposalIds.first));
      clock.elapse(const Duration(minutes: 10));
      expect(
        proposalIds,
        hasLength(5),
        reason: 'retry the same round only within its acknowledgement lifetime',
      );
      expect(proposalIds.skip(2), everyElement(failedRound));
      unawaited(service.requestQuiescence(id, ignoreThreshold: true));
      clock.flushMicrotasks();
      expect(proposalIds, hasLength(6));
      unawaited(service.close());
      clock.flushMicrotasks();
      clock.elapse(const Duration(minutes: 2));
      expect(proposalIds, hasLength(6), reason: 'close cancels queued retries');
      clock.flushMicrotasks();
      unawaited(storage.close());
      clock.flushMicrotasks();
      errorJournal.clear();
    });
  });

  test('compaction retry retains the completed editor round', () {
    fakeAsync((clock) {
      T run<T>(Future<T> operation) {
        late T value;
        unawaited(operation.then((result) => value = result));
        clock.flushMicrotasks();
        return value;
      }

      final ownerStorage = FakeHvContainer().storage();
      final editorStorage = FakeHvContainer().storage();
      final ownerStore = _RefusedCompactionStore(ownerStorage);
      final editorStore = CloudDocumentStore(editorStorage);
      final owner = _id(1), editor = _id(2);
      final sent = <({NodeId peer, String documentId, String json})>[];
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      DateTime now() => DateTime.fromMillisecondsSinceEpoch(
        9000 + clock.elapsed.inMilliseconds,
      );
      final ownerService = _service(
        self: owner,
        store: ownerStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(176),
        automaticCompactionEntries: 2,
        automaticQuiescenceDelay: Duration.zero,
        now: now,
        elapsed: () => clock.elapsed,
      );
      final editorService = _service(
        self: editor,
        store: editorStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(editor, 2),
        random: Random(177),
        now: now,
        elapsed: () => clock.elapsed,
      );
      run(ownerStorage.open(password: 'pw', createIfMissing: true));
      run(editorStorage.open(password: 'pw', createIfMissing: true));
      final id = run(ownerService.createDocument())!.documentId;
      expect(
        run(ownerService.grant(id, editor, CloudDocumentRole.editor)),
        isNotNull,
      );
      final invite = sent.single;
      expect(run(editorService.ingest(owner, invite.json)), isTrue);
      expect(run(editorService.adopt(id)), isTrue);
      sent.clear();
      expect(
        run(
          ownerService.appendRichTextEdits(id, [
            CloudRichTextEdit.insert(afterAtomId: null, text: 'shared edit'),
          ]),
        ),
        isNotNull,
      );
      clock.elapse(Duration.zero);
      final proposal = sent.singleWhere(
        (entry) =>
            CloudDocumentFrame.decode(entry.json)!.kind ==
            CloudDocumentFrameKind.quiescence,
      );
      final delta = sent.singleWhere(
        (entry) =>
            CloudDocumentFrame.decode(entry.json)!.kind ==
            CloudDocumentFrameKind.delta,
      );
      expect(run(editorService.ingest(owner, delta.json)), isTrue);
      sent.clear();
      expect(run(editorService.ingest(owner, proposal.json)), isTrue);
      final ack = sent.single;
      sent.clear();
      ownerStore.refuseNextCompaction = true;
      expect(run(ownerService.ingest(editor, ack.json)), isTrue);
      expect(ownerStore.compactionAttempts, 1);
      expect(ownerService.quiescenceStatus(id)!.complete, isTrue);
      expect(sent, isEmpty);
      clock.elapse(const Duration(minutes: 1));
      expect(ownerStore.compactionAttempts, 2);
      final snapshot = CloudDocumentFrame.decode(sent.single.json)!;
      expect(snapshot.kind, CloudDocumentFrameKind.snapshot);
      expect(snapshot.root.generation, 1);
      expect(run(editorService.ingest(owner, snapshot.encode())), isTrue);
      expect(run(editorService.loadRichText(id))!.snapshot.text, 'shared edit');
      expect(run(ownerService.loadRichText(id))!.snapshot.text, 'shared edit');
      unawaited(ownerService.close());
      unawaited(editorService.close());
      clock.flushMicrotasks();
      unawaited(ownerStorage.close());
      unawaited(editorStorage.close());
      clock.flushMicrotasks();
      errorJournal.clear();
    });
  });

  test(
    'automatic quiescence ACK compacts only an exact frozen editor state',
    () async {
      final owner = _id(1);
      final editor = _id(2);
      var ownerWall = DateTime.utc(2030);
      var editorWall = DateTime.utc(2040);
      var ownerElapsed = Duration.zero;
      var editorElapsed = Duration.zero;
      var editorUptime = const Duration(hours: 50);
      Future<BootSessionClock?> editorBoot() async =>
          BootSessionClock('a' * 64, () => editorUptime);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final ownerStore = await _openStore(FakeHvContainer());
      final editorStore = await _openStore(FakeHvContainer());
      final sent = <({NodeId peer, String documentId, String json})>[];
      final ownerService = _service(
        self: owner,
        store: ownerStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(181),
        now: () => ownerWall,
        elapsed: () => ownerElapsed,
        automaticCompactionEntries: 3,
        automaticQuiescenceDelay: Duration.zero,
      );
      var editorService = _service(
        self: editor,
        store: editorStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(editor, 2),
        random: Random(182),
        now: () => editorWall,
        elapsed: () => editorElapsed,
        bootClock: editorBoot,
      );

      final id = (await ownerService.createDocument())!.documentId;
      await ownerService.grant(id, editor, CloudDocumentRole.editor);
      final invite = sent
          .map((entry) => CloudDocumentFrame.decode(entry.json))
          .whereType<CloudDocumentFrame>()
          .firstWhere((frame) => frame.kind == CloudDocumentFrameKind.invite);
      expect(await editorService.ingest(owner, invite.encode()), isTrue);
      expect(await editorService.adopt(id), isTrue);

      sent.clear();
      final base = (await ownerService.loadRichText(id))!;
      expect(
        await ownerService.saveRichText(
          id,
          base: base.snapshot,
          text: 'automatic cut',
          styles: List.filled(13, const CloudRichTextStyle(bold: true)),
        ),
        isNotNull,
      );
      for (var attempt = 0; attempt < 20; attempt++) {
        await Future<void>.delayed(Duration.zero);
        if (sent.any(
          (entry) =>
              CloudDocumentFrame.decode(entry.json)?.kind ==
              CloudDocumentFrameKind.quiescence,
        )) {
          break;
        }
      }
      final delta = sent.firstWhere(
        (entry) =>
            CloudDocumentFrame.decode(entry.json)?.kind ==
            CloudDocumentFrameKind.delta,
      );
      final proposal = sent.firstWhere(
        (entry) =>
            CloudDocumentFrame.decode(entry.json)?.kind ==
            CloudDocumentFrameKind.quiescence,
      );
      expect(await editorService.ingest(owner, delta.json), isTrue);
      sent.clear();
      // Freezing the document is the owner's call. A quiescence proposal
      // arriving from anyone else must be refused before it can stall edits.
      expect(
        await editorService.ingest(editor, proposal.json),
        isFalse,
        reason: 'only the document owner may propose quiescence',
      );
      expect(sent, isEmpty, reason: 'and it must not be acknowledged');
      expect(await editorService.ingest(owner, proposal.json), isTrue);
      final ack = sent.singleWhere(
        (entry) =>
            CloudDocumentFrame.decode(entry.json)?.kind ==
            CloudDocumentFrameKind.quiescenceAck,
      );
      editorWall = editorWall.add(const Duration(days: 3650));
      editorElapsed += const Duration(seconds: 30);
      editorUptime += const Duration(seconds: 30);
      final frozen = (await editorService.loadRichText(id))!;
      expect(
        await editorService.saveRichText(
          id,
          base: frozen.snapshot,
          text: 'must wait',
          styles: List.filled(9, const CloudRichTextStyle()),
        ),
        isNull,
        reason: 'an ACK is a short write-freeze, not a racy observation',
      );
      await editorService.close();
      editorElapsed = Duration.zero;
      editorService = _service(
        self: editor,
        store: editorStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(editor, 2),
        random: Random(186),
        now: () => editorWall,
        elapsed: () => editorElapsed,
        bootClock: editorBoot,
      );
      final afterRestart = (await editorService.loadRichText(id))!;
      expect(
        await editorService.saveRichText(
          id,
          base: afterRestart.snapshot,
          text: 'restart must still wait',
          styles: List.filled(23, const CloudRichTextStyle()),
        ),
        isNull,
        reason: 'the prepare marker must survive an application restart',
      );

      sent.clear();
      ownerWall = ownerWall.subtract(const Duration(days: 3650));
      ownerElapsed += const Duration(seconds: 30);
      expect(await ownerService.ingest(editor, ack.json), isTrue);
      CloudDocumentFrame? transition;
      for (var attempt = 0; attempt < 50; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
        for (final entry in sent) {
          final frame = CloudDocumentFrame.decode(entry.json);
          if (frame != null && frame.root.generation == 1) transition = frame;
        }
        if (transition != null) break;
      }
      expect(transition, isNotNull);
      expect((await ownerStore.load(id))!.root.generation, 1);
      expect(await editorService.ingest(owner, transition!.encode()), isTrue);
      final after = (await editorService.loadRichText(id))!;
      expect(after.snapshot.text, 'automatic cut');
      expect(
        await editorService.saveRichText(
          id,
          base: after.snapshot,
          text: 'automatic cut!',
          styles: [
            ...after.snapshot.atoms.map((atom) => atom.style),
            const CloudRichTextStyle(underline: true),
          ],
        ),
        isNotNull,
        reason: 'the accepted root transition releases the writer',
      );
      await ownerService.close();
      await editorService.close();
    },
  );

  test(
    'automatic compaction rechecks the elapsed round before durable commit',
    () async {
      final owner = _id(1), editor = _id(2);
      final ownerStore = await _openStore(FakeHvContainer());
      final editorStore = await _openStore(FakeHvContainer());
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final sent = <({NodeId peer, String documentId, String json})>[];
      var elapsed = Duration.zero;
      final started = Completer<void>();
      final ownerService = _service(
        self: owner,
        store: ownerStore,
        envelopes: envelopes,
        sent: sent,
        random: Random(927),
        elapsed: () => elapsed,
        signer: _DelayedCutSigner(owner, 1, () {
          elapsed += const Duration(minutes: 3);
          if (!started.isCompleted) started.complete();
        }),
      );
      final editorService = _service(
        self: editor,
        store: editorStore,
        envelopes: envelopes,
        sent: sent,
        random: Random(928),
        signer: _Signer(editor, 2),
      );
      addTearDown(ownerService.close);
      addTearDown(editorService.close);
      final id = (await ownerService.createDocument())!.documentId;
      await ownerService.grant(id, editor, CloudDocumentRole.editor);
      expect(await editorService.ingest(owner, sent.single.json), isTrue);
      expect(await editorService.adopt(id), isTrue);
      sent.clear();
      expect(
        await ownerService.requestQuiescence(id, ignoreThreshold: true),
        isTrue,
      );
      final proposal = sent.single;
      sent.clear();
      expect(await editorService.ingest(owner, proposal.json), isTrue);
      final ack = sent.single;
      sent.clear();
      expect(await ownerService.ingest(editor, ack.json), isTrue);
      await started.future.timeout(const Duration(seconds: 2));
      // The next serialized request joins the previous automatic attempt.
      expect(
        await ownerService.requestQuiescence(id, ignoreThreshold: true),
        isTrue,
      );
      expect((await ownerStore.load(id))!.root.generation, 0);
      expect(
        sent.every(
          (row) => CloudDocumentFrame.decode(row.json)!.root.generation == 0,
        ),
        isTrue,
      );
    },
  );

  for (final sameBoot in [true, false]) {
    test(
      'editor freeze has a bounded local duration after restart (same boot: $sameBoot)',
      () async {
        final owner = _id(1), editor = _id(2);
        final ownerStore = await _openStore(FakeHvContainer());
        final editorStore = await _openStore(FakeHvContainer());
        final envelopes = CloudDocumentEnvelopeService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        );
        final sent = <({NodeId peer, String documentId, String json})>[];
        final ownerService = _service(
          self: owner,
          store: ownerStore,
          envelopes: envelopes,
          sent: sent,
          signer: _Signer(owner, 1),
          random: Random(925),
        );
        addTearDown(ownerService.close);
        var wall = DateTime.utc(2030);
        var elapsed = Duration.zero;
        var uptime = const Duration(hours: 10);
        var marker = 'a' * 64;
        CloudDocumentReplicationService openEditor() {
          final service = _service(
            self: editor,
            store: editorStore,
            envelopes: envelopes,
            sent: sent,
            signer: _Signer(editor, 2),
            random: Random(926),
            now: () => wall,
            elapsed: () => elapsed,
            bootClock: () async => BootSessionClock(marker, () => uptime),
          );
          addTearDown(service.close);
          return service;
        }

        var editorService = openEditor();
        final id = (await ownerService.createDocument())!.documentId;
        await ownerService.grant(id, editor, CloudDocumentRole.editor);
        final invite = sent.single;
        expect(await editorService.ingest(owner, invite.json), isTrue);
        expect(await editorService.adopt(id), isTrue);
        sent.clear();
        expect(
          await ownerService.requestQuiescence(id, ignoreThreshold: true),
          isTrue,
        );
        final proposal = sent.single;
        sent.clear();
        expect(await editorService.ingest(owner, proposal.json), isTrue);
        expect(
          (await editorStore.loadQuiescenceFreeze(id))?.bootDeadline?.marker,
          marker,
        );
        Future<CloudDocumentMutationResult?> edit() =>
            editorService.appendRichTextEdits(id, [
              CloudRichTextEdit.insert(afterAtomId: null, text: 'normal edit'),
            ]);
        expect(await edit(), isNull);
        await editorService.close();

        wall = wall.add(const Duration(days: 3650));
        elapsed = Duration.zero;
        uptime += const Duration(minutes: 5);
        if (!sameBoot) {
          marker = 'b' * 64;
          uptime = const Duration(minutes: 1);
        }
        editorService = openEditor();
        expect(
          await edit(),
          isNull,
          reason: 'calendar correction cannot end the local freeze',
        );
        final witness = (await editorStore.loadQuiescenceFreeze(
          id,
        ))?.bootDeadline;
        expect(witness?.marker, marker);
        expect(witness, isNotNull);
        final remaining = sameBoot
            ? const Duration(minutes: 5)
            : const Duration(minutes: 10);
        await editorService.close();

        // Another same-boot app restart does not begin either window anew.
        uptime += remaining - const Duration(seconds: 1);
        elapsed = Duration.zero;
        wall = wall.subtract(const Duration(days: 3650));
        editorService = openEditor();
        expect(await edit(), isNull);
        uptime += const Duration(seconds: 1);
        elapsed += const Duration(seconds: 1);
        expect(await edit(), isNotNull);
        expect(await editorStore.loadQuiescenceFreeze(id), isNull);
        expect(
          (await editorService.loadRichText(id))!.snapshot.text,
          'normal edit',
        );
      },
    );
  }

  test(
    'quiescence returns an offline branch and rejects a stale ACK',
    () async {
      const ownerNowMs = 9000;
      var ownerElapsed = Duration.zero;
      final owner = _id(1);
      final editor = _id(2);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final ownerStore = await _openStore(FakeHvContainer());
      final editorStore = await _openStore(FakeHvContainer());
      final sent = <({NodeId peer, String documentId, String json})>[];
      final ownerService = _service(
        self: owner,
        store: ownerStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(183),
        now: () => DateTime.fromMillisecondsSinceEpoch(ownerNowMs),
        elapsed: () => ownerElapsed,
      );
      final editorService = _service(
        self: editor,
        store: editorStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(editor, 2),
        random: Random(184),
      );
      final id = (await ownerService.createDocument())!.documentId;
      await ownerService.grant(id, editor, CloudDocumentRole.editor);
      final invite = sent
          .map((entry) => CloudDocumentFrame.decode(entry.json))
          .whereType<CloudDocumentFrame>()
          .firstWhere((frame) => frame.kind == CloudDocumentFrameKind.invite);
      expect(await editorService.ingest(owner, invite.encode()), isTrue);
      expect(await editorService.adopt(id), isTrue);

      sent.clear();
      final editorState = (await editorService.loadRichText(id))!;
      await editorService.saveRichText(
        id,
        base: editorState.snapshot,
        text: 'offline branch',
        styles: List.filled(14, const CloudRichTextStyle()),
      );
      final offlineDelta = sent.single;
      sent.clear();
      expect(
        await ownerService.requestQuiescence(id, ignoreThreshold: true),
        isTrue,
      );
      final staleProposal = sent.single;
      sent.clear();
      expect(await editorService.ingest(owner, staleProposal.json), isTrue);
      expect(
        sent.any(
          (entry) =>
              CloudDocumentFrame.decode(entry.json)?.kind ==
              CloudDocumentFrameKind.quiescenceAck,
        ),
        isFalse,
      );
      final returnedDelta = sent.singleWhere(
        (entry) =>
            CloudDocumentFrame.decode(entry.json)?.kind ==
            CloudDocumentFrameKind.delta,
      );
      expect(await ownerService.ingest(editor, returnedDelta.json), isTrue);
      expect(
        (await ownerService.loadRichText(id))!.snapshot.text,
        'offline branch',
      );

      sent.clear();
      expect(
        await ownerService.requestQuiescence(id, ignoreThreshold: true),
        isTrue,
      );
      final exactProposal = sent.single;
      sent.clear();
      expect(await editorService.ingest(owner, exactProposal.json), isTrue);
      final oldAck = sent.single;

      ownerElapsed += const Duration(minutes: 3);
      expect(ownerService.quiescenceStatus(id), isNull);
      sent.clear();
      expect(
        await ownerService.requestQuiescence(id, ignoreThreshold: true),
        isTrue,
      );
      final renewedProposal = CloudDocumentFrame.decode(sent.single.json)!;
      final oldAckFrame = CloudDocumentFrame.decode(oldAck.json)!;
      expect(
        renewedProposal.quiescenceId,
        isNot(oldAckFrame.quiescenceId),
        reason: 'an expired round must receive a fresh random challenge',
      );
      expect(await ownerService.ingest(editor, oldAck.json), isFalse);

      final ownerState = (await ownerService.loadRichText(id))!;
      await ownerService.saveRichText(
        id,
        base: ownerState.snapshot,
        text: 'offline branch changed',
        styles: List.filled(22, const CloudRichTextStyle()),
      );
      expect(await ownerService.ingest(editor, oldAck.json), isFalse);
      expect((await ownerStore.load(id))!.root.generation, 0);
      expect(
        await ownerService.ingest(_id(9), oldAck.json),
        isFalse,
        reason: 'a copied member ACK cannot be replayed by another peer',
      );
      // The original offline packet is equivalent to the returned delta and
      // remains a harmless deduplicated replay.
      expect(await ownerService.ingest(editor, offlineDelta.json), isTrue);
      await ownerService.close();
      await editorService.close();
    },
  );

  test(
    'owner ingests member ACK while durable proposal send is still pending',
    () async {
      final owner = _id(1);
      final editor = _id(2);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final ownerStore = await _openStore(FakeHvContainer());
      final editorStore = await _openStore(FakeHvContainer());
      final sent = <({NodeId peer, String documentId, String json})>[];
      var blockOwnerSend = false;
      var sendGate = Completer<void>();
      final ownerService = CloudDocumentReplicationService(
        localNodeId: owner,
        ourCertVersion: 0,
        store: ownerStore,
        envelopes: envelopes,
        sendFrame: (peer, documentId, json) async {
          sent.add((peer: peer, documentId: documentId, json: json));
          if (blockOwnerSend) await sendGate.future;
        },
        signer: _Signer(owner, 1),
        verifyRoot: (_) => true,
        verifyControl: (_) => true,
        verifyOperation: (_) => true,
        verifyQuiescenceAck: (_) => true,
        now: () => DateTime.fromMillisecondsSinceEpoch(9000),
        random: Random(187),
      );
      final editorService = _service(
        self: editor,
        store: editorStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(editor, 2),
        random: Random(188),
      );
      final id = (await ownerService.createDocument())!.documentId;
      await ownerService.grant(id, editor, CloudDocumentRole.editor);
      final invite = sent
          .map((entry) => CloudDocumentFrame.decode(entry.json))
          .whereType<CloudDocumentFrame>()
          .firstWhere((frame) => frame.kind == CloudDocumentFrameKind.invite);
      expect(await editorService.ingest(owner, invite.encode()), isTrue);
      expect(await editorService.adopt(id), isTrue);

      sent.clear();
      blockOwnerSend = true;
      final request = ownerService.requestQuiescence(id, ignoreThreshold: true);
      for (var attempt = 0; attempt < 20 && sent.isEmpty; attempt++) {
        await Future<void>.delayed(Duration.zero);
      }
      final proposal = sent.single;
      sent.clear();
      expect(await editorService.ingest(owner, proposal.json), isTrue);
      final ack = sent.single;
      expect(
        await ownerService
            .ingest(editor, ack.json)
            .timeout(const Duration(seconds: 1)),
        isTrue,
        reason: 'network await must not retain the document serialization lock',
      );
      sendGate.complete();
      expect(await request, isTrue);
      for (var attempt = 0; attempt < 50; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
        final stored = await ownerStore.load(id);
        final generation = stored?.root.generation;
        stored?.wipeLocalEpochKeys();
        if (generation == 1) break;
      }
      final compacted = (await ownerStore.load(id))!;
      expect(compacted.root.generation, 1);
      compacted.wipeLocalEpochKeys();
      blockOwnerSend = false;
      await ownerService.close();
      await editorService.close();
    },
  );

  test(
    'offline editor blocks automatic compaction until owner revokes it',
    () async {
      final owner = _id(1);
      final editor = _id(2);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final store = await _openStore(FakeHvContainer());
      final sent = <({NodeId peer, String documentId, String json})>[];
      final service = _service(
        self: owner,
        store: store,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(185),
      );
      final id = (await service.createDocument())!.documentId;
      await service.grant(id, editor, CloudDocumentRole.editor);
      sent.clear();
      expect(
        await service.requestQuiescence(id, ignoreThreshold: true),
        isTrue,
      );
      expect(service.quiescenceStatus(id)!.complete, isFalse);
      await Future<void>.delayed(Duration.zero);
      expect((await store.load(id))!.root.generation, 0);

      expect(await service.revoke(id, editor), isNotNull);
      sent.clear();
      expect(
        await service.requestQuiescence(id, ignoreThreshold: true),
        isTrue,
      );
      for (var attempt = 0; attempt < 50; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
        final stored = await store.load(id);
        final generation = stored?.root.generation;
        stored?.wipeLocalEpochKeys();
        if (generation == 1) break;
      }
      final compacted = (await store.load(id))!;
      expect(compacted.root.generation, 1);
      compacted.wipeLocalEpochKeys();
      await service.close();
    },
  );

  test(
    'an editor cannot pass off another editor quiescence ACK as its own',
    () async {
      // A quiescence round completes when EVERY required editor has confirmed
      // it reached the frozen state; completion schedules compaction, which
      // discards history. So an editor who fills its own slot with someone
      // else's confirmation forces the owner to compact away history that this
      // editor may still need. The ACK relayed below is genuine and correctly
      // signed -- only the sender differs -- so the signature check cannot be
      // what refuses it.
      final owner = _id(1);
      final editorA = _id(2);
      final editorB = _id(3);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final ownerStore = await _openStore(FakeHvContainer());
      final storeA = await _openStore(FakeHvContainer());
      final storeB = await _openStore(FakeHvContainer());
      final sent = <({NodeId peer, String documentId, String json})>[];
      final ownerService = _service(
        self: owner,
        store: ownerStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(191),
      );
      final serviceA = _service(
        self: editorA,
        store: storeA,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(editorA, 2),
        random: Random(192),
      );
      final serviceB = _service(
        self: editorB,
        store: storeB,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(editorB, 3),
        random: Random(193),
      );

      final id = (await ownerService.createDocument())!.documentId;
      await ownerService.grant(id, editorA, CloudDocumentRole.editor);
      await ownerService.grant(id, editorB, CloudDocumentRole.editor);
      for (final entry in sent.where((entry) => entry.peer == editorA)) {
        await serviceA.ingest(owner, entry.json);
      }
      for (final entry in sent.where((entry) => entry.peer == editorB)) {
        await serviceB.ingest(owner, entry.json);
      }
      expect(await serviceA.adopt(id), isTrue);
      expect(await serviceB.adopt(id), isTrue);

      sent.clear();
      expect(
        await ownerService.requestQuiescence(id, ignoreThreshold: true),
        isTrue,
      );
      expect(ownerService.quiescenceStatus(id)!.requiredEditors, {
        editorA.hex,
        editorB.hex,
      });
      final proposal = sent.firstWhere((entry) => entry.peer == editorA);
      sent.clear();
      expect(await serviceA.ingest(owner, proposal.json), isTrue);
      final ackFromA = sent.singleWhere(
        (entry) =>
            CloudDocumentFrame.decode(entry.json)?.kind ==
            CloudDocumentFrameKind.quiescenceAck,
      );

      expect(
        await ownerService.ingest(editorB, ackFromA.json),
        isFalse,
        reason: 'an ACK counts only for the peer that actually sent it',
      );
      expect(
        ownerService.quiescenceStatus(id)!.acknowledgedEditors,
        isNot(contains(editorB.hex)),
      );

      // The same bytes from their real author must still be accepted, or the
      // assertions above would hold for a round that accepts nothing at all.
      expect(await ownerService.ingest(editorA, ackFromA.json), isTrue);
      final status = ownerService.quiescenceStatus(id)!;
      expect(status.acknowledgedEditors, contains(editorA.hex));
      expect(
        status.complete,
        isFalse,
        reason: 'the round must still wait for the editor that never acked',
      );

      await ownerService.close();
      await serviceA.close();
      await serviceB.close();
    },
  );

  for (final adopted in [true, false]) {
    test(
      'out-of-order owner root receipts stay retryable (adopted=$adopted)',
      () async {
        final owner = _id(1), member = _id(2);
        final envelopes = CloudDocumentEnvelopeService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        );
        final ownerStore = await _openStore(FakeHvContainer());
        final memberStore = await _openStore(FakeHvContainer());
        final sent = <({NodeId peer, String documentId, String json})>[];
        final ownerService = _service(
          self: owner,
          store: ownerStore,
          envelopes: envelopes,
          sent: sent,
          signer: _Signer(owner, 1),
          random: Random(271),
        );
        final memberService = _service(
          self: member,
          store: memberStore,
          envelopes: envelopes,
          sent: sent,
          signer: _Signer(member, 2),
          random: Random(272),
        );
        addTearDown(ownerService.close);
        addTearDown(memberService.close);
        final id = (await ownerService.createDocument())!.documentId;
        expect(
          await ownerService.grant(id, member, CloudDocumentRole.viewer),
          isNotNull,
        );
        expect(await memberService.ingest(owner, sent.single.json), isTrue);
        if (adopted) expect(await memberService.adopt(id), isTrue);
        sent.clear();
        await ownerService.appendRichTextEdits(id, [
          CloudRichTextEdit.insert(afterAtomId: null, text: 'first'),
        ]);
        sent.clear();
        expect((await ownerService.compactDocument(id))!.generation, 1);
        final first = sent.single.json;
        sent.clear();
        await ownerService.appendRichTextEdits(id, [
          CloudRichTextEdit.insert(afterAtomId: null, text: 'second'),
        ]);
        final delta = sent.single.json;
        sent.clear();
        expect((await ownerService.compactDocument(id))!.generation, 2);
        final second = sent.single.json;
        // This is the actual handler result used by Messaging to decide
        // whether it may acknowledge and retire the complete transfer.
        expect(await memberService.ingestForTransport(owner, second), isFalse);
        if (adopted) {
          expect(await memberService.ingestForTransport(owner, delta), isFalse);
          final held = (await memberStore.load(id))!;
          expect(held.root.generation, 0);
          held.wipeLocalEpochKeys();
        } else {
          // Inert offers can consume a complete direct transition regardless
          // of its original publication kind; the skipped root still waits.
          expect(
            (await memberService.pendingInvites()).single.frame.root.generation,
            0,
          );
        }
        expect(await memberService.ingestForTransport(owner, first), isTrue);
        expect(await memberService.ingestForTransport(owner, delta), isTrue);
        expect(await memberService.ingestForTransport(owner, second), isTrue);
        if (!adopted) expect(await memberService.adopt(id), isTrue);
        final finalState = (await memberStore.load(id))!;
        expect(finalState.root.generation, 2);
        finalState.wipeLocalEpochKeys();
        expect(
          (await memberService.loadRichText(id))!.snapshot.text,
          (await ownerService.loadRichText(id))!.snapshot.text,
        );
        expect(
          await memberService.ingestForTransport(owner, first),
          isTrue,
          reason: 'old replays are terminal, not a new missing-predecessor job',
        );
      },
    );
  }

  test('a direct root transition waits for an earlier epoch update', () async {
    final owner = _id(1), member = _id(2);
    final envelopes = CloudDocumentEnvelopeService(
      LoopbackMailboxCrypto(senderForOpen: owner),
    );
    final ownerStore = await _openStore(FakeHvContainer());
    final memberStore = await _openStore(FakeHvContainer());
    final sent = <({NodeId peer, String documentId, String json})>[];
    final ownerService = _service(
      self: owner,
      store: ownerStore,
      envelopes: envelopes,
      sent: sent,
      signer: _Signer(owner, 1),
      random: Random(273),
    );
    final memberService = _service(
      self: member,
      store: memberStore,
      envelopes: envelopes,
      sent: sent,
      signer: _Signer(member, 2),
      random: Random(274),
    );
    addTearDown(ownerService.close);
    addTearDown(memberService.close);
    final id = (await ownerService.createDocument())!.documentId;
    expect(
      await ownerService.grant(id, member, CloudDocumentRole.viewer),
      isNotNull,
    );
    expect(await memberService.ingest(owner, sent.single.json), isTrue);
    expect(await memberService.adopt(id), isTrue);
    sent.clear();
    expect(await ownerService.rotateEpoch(id), isNotNull);
    final epochUpdate = sent.single.json;
    sent.clear();
    expect((await ownerService.compactDocument(id))!.generation, 1);
    final nextRoot = sent.single.json;
    expect(await memberService.ingestForTransport(owner, nextRoot), isFalse);
    expect(await memberService.ingestForTransport(owner, epochUpdate), isTrue);
    expect(await memberService.ingestForTransport(owner, nextRoot), isTrue);
    final held = (await memberStore.load(id))!;
    expect(held.root.generation, 1);
    held.wipeLocalEpochKeys();
  });

  test(
    'signed root compaction shrinks history, converges and rejects replay',
    () async {
      final owner = _id(1);
      final editor = _id(2);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final ownerContainer = FakeHvContainer();
      final editorContainer = FakeHvContainer();
      final ownerStore = await _openStore(ownerContainer);
      final editorStore = await _openStore(editorContainer);
      final sent = <({NodeId peer, String documentId, String json})>[];
      final ownerService = _service(
        self: owner,
        store: ownerStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(201),
      );
      final editorService = _service(
        self: editor,
        store: editorStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(editor, 2),
        random: Random(202),
      );

      final documentId = (await ownerService.createDocument())!.documentId;
      var ownerState = (await ownerService.loadRichText(documentId))!;
      await ownerService.saveRichText(
        documentId,
        base: ownerState.snapshot,
        text: 'before compaction',
        styles: List.filled(17, const CloudRichTextStyle(bold: true)),
      );
      await ownerService.grant(documentId, editor, CloudDocumentRole.editor);
      final invite = CloudDocumentFrame.decode(sent.removeLast().json)!;
      expect(await editorService.ingest(owner, invite.encode()), isTrue);
      expect(await editorService.adopt(documentId), isTrue);
      var editorState = (await editorService.loadRichText(documentId))!;
      await editorService.saveRichText(
        documentId,
        base: editorState.snapshot,
        text: 'before compaction plus editor',
        styles: List.filled(29, const CloudRichTextStyle(italic: true)),
      );
      final editorDelta = CloudDocumentFrame.decode(sent.removeLast().json)!;
      expect(await ownerService.ingest(editor, editorDelta.encode()), isTrue);
      ownerState = (await ownerService.loadRichText(documentId))!;
      expect(ownerState.snapshot.text, 'before compaction plus editor');

      final oldStored = (await ownerStore.load(documentId))!;
      final oldFrame = CloudDocumentFrame(
        kind: CloudDocumentFrameKind.snapshot,
        root: oldStored.root,
        controls: oldStored.controls,
        operations: oldStored.operations,
        envelopes: oldStored.envelopes,
        payloads: oldStored.payloads,
      );
      expect(oldStored.operations.length, greaterThan(1));
      expect(oldStored.controls, isNotEmpty);
      expect(oldStored.envelopes.length, greaterThan(1));
      oldStored.wipeLocalEpochKeys();

      sent.clear();
      final compacted = await ownerService.compactDocument(documentId);
      expect(compacted, isNotNull);
      expect(compacted!.generation, 1);
      expect(compacted.controlsBefore, greaterThan(0));
      expect(compacted.operationsBefore, greaterThan(1));
      expect(compacted.operationsAfter, 1);
      expect(sent, hasLength(1));
      final compactFrame = CloudDocumentFrame.decode(sent.single.json)!;
      expect(compactFrame.root.version, 2);
      expect(compactFrame.root.generation, 1);
      expect(compactFrame.controls, isEmpty);
      expect(compactFrame.operations, hasLength(1));
      expect(compactFrame.envelopes, hasLength(1));
      expect(await editorService.ingest(owner, compactFrame.encode()), isTrue);
      ownerState = (await ownerService.loadRichText(documentId))!;
      editorState = (await editorService.loadRichText(documentId))!;
      expect(editorState.snapshot.text, ownerState.snapshot.text);
      expect(
        editorState.snapshot.atoms.every((atom) => atom.style.italic),
        isTrue,
      );

      expect(
        await editorService.ingest(owner, oldFrame.encode()),
        isFalse,
        reason: 'a pre-compaction root must never downgrade local state',
      );
      final forkRootJson = Map<String, dynamic>.from(compactFrame.root.toJson())
        ..['gen'] = 2
        ..['prevRoot'] = _hash(99);
      final fork = CloudDocumentFrame(
        kind: CloudDocumentFrameKind.snapshot,
        root: CloudDocumentRoot.fromJson(forkRootJson)!,
        controls: compactFrame.controls,
        operations: compactFrame.operations,
        envelopes: compactFrame.envelopes,
        payloads: compactFrame.payloads,
      );
      expect(await editorService.ingest(owner, fork.encode()), isFalse);

      sent.clear();
      editorState = (await editorService.loadRichText(documentId))!;
      expect(
        await editorService.saveRichText(
          documentId,
          base: editorState.snapshot,
          text: '${editorState.snapshot.text}!',
          styles: [
            ...editorState.snapshot.atoms.map((atom) => atom.style),
            const CloudRichTextStyle(underline: true),
          ],
        ),
        isNotNull,
      );
      final postCompactDelta = CloudDocumentFrame.decode(
        sent.removeLast().json,
      )!;
      expect(
        await ownerService.ingest(editor, postCompactDelta.encode()),
        isTrue,
      );
      expect(
        (await ownerService.loadRichText(documentId))!.snapshot.text,
        'before compaction plus editor!',
      );

      sent.clear();
      expect(
        await ownerService.setRole(
          documentId,
          editor,
          CloudDocumentRole.viewer,
        ),
        isNotNull,
      );
      final aclFrame = CloudDocumentFrame.decode(sent.single.json)!;
      expect(aclFrame.controls.single.seq, 1);
      expect(
        aclFrame.controls.single.prevControlHash,
        aclFrame.root.baseControlHash,
      );
      expect(await editorService.ingest(owner, aclFrame.encode()), isTrue);
      expect(
        (await editorService.loadRichText(documentId))!.localRole,
        CloudDocumentRole.viewer,
      );

      final restartedOwner = _service(
        self: owner,
        store: ownerStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
      );
      expect(
        (await restartedOwner.loadRichText(documentId))!.snapshot.text,
        'before compaction plus editor!',
      );
    },
  );

  test('task and calendar compaction preserve typed rows', () async {
    for (final kind in [
      CloudDocumentKind.taskList,
      CloudDocumentKind.calendar,
    ]) {
      final owner = _id(kind == CloudDocumentKind.taskList ? 3 : 4);
      final store = await _openStore(FakeHvContainer());
      final service = _service(
        self: owner,
        store: store,
        envelopes: CloudDocumentEnvelopeService(
          LoopbackMailboxCrypto(senderForOpen: owner),
        ),
        sent: [],
        signer: _Signer(owner, owner.bytes.first),
        random: Random(kind.index + 300),
      );
      final documentId = (await service.createDocument(
        kind: kind,
        codec: cloudCollectionCodec(kind)!,
      ))!.documentId;
      final entityId = _hash(kind.index + 80);
      final state = (await service.loadCollection(documentId))!;
      final fields = kind == CloudDocumentKind.taskList
          ? CloudTask(
              id: entityId,
              title: 'Task',
              notes: 'kept',
              completed: true,
              position: 7,
            ).toFields()
          : CloudCalendarEvent(
              id: entityId,
              title: 'Event',
              notes: 'kept',
              startAtMs: 100,
              endAtMs: 200,
              allDay: false,
              location: 'Here',
            ).toFields();
      await service.appendCollectionEdits(documentId, [
        CloudCollectionEdit.create(entityId, fields),
        CloudCollectionEdit.patch(entityId, {'notes': 'preserved'}),
      ], parentOperationIds: state.snapshot.headOperationIds);
      final result = await service.compactDocument(documentId);
      expect(result, isNotNull);
      expect(result!.operationsAfter, 1);
      final after = (await service.loadCollection(documentId))!;
      expect(after.snapshot.rows.single.id, entityId);
      expect(after.snapshot.rows.single.fields['notes'], 'preserved');
      final stored = (await store.load(documentId))!;
      expect(stored.root.generation, 1);
      expect(stored.controls, isEmpty);
      expect(stored.operations, hasLength(1));
      expect(stored.envelopes, hasLength(1));
      stored.wipeLocalEpochKeys();
      expect(await service.compactDocument(documentId), isNotNull);
      final twice = (await store.load(documentId))!;
      expect(twice.root.generation, 2);
      expect(twice.operations, hasLength(1));
      twice.wipeLocalEpochKeys();
    }
  });

  test('replica with an unsynchronized edit rejects compaction cut', () async {
    final owner = _id(1);
    final editor = _id(2);
    final envelopes = CloudDocumentEnvelopeService(
      LoopbackMailboxCrypto(senderForOpen: owner),
    );
    final sent = <({NodeId peer, String documentId, String json})>[];
    final ownerService = _service(
      self: owner,
      store: await _openStore(FakeHvContainer()),
      envelopes: envelopes,
      sent: sent,
      signer: _Signer(owner, 1),
      random: Random(401),
    );
    final editorService = _service(
      self: editor,
      store: await _openStore(FakeHvContainer()),
      envelopes: envelopes,
      sent: sent,
      signer: _Signer(editor, 2),
      random: Random(402),
    );
    final id = (await ownerService.createDocument())!.documentId;
    await ownerService.grant(id, editor, CloudDocumentRole.editor);
    final invite = CloudDocumentFrame.decode(sent.removeLast().json)!;
    expect(await editorService.ingest(owner, invite.encode()), isTrue);
    expect(await editorService.adopt(id), isTrue);
    expect(
      await editorService.compactDocument(id),
      isNull,
      reason: 'an editor cannot mint a replacement owner root',
    );

    final before = (await editorService.loadRichText(id))!;
    sent.clear();
    await editorService.saveRichText(
      id,
      base: before.snapshot,
      text: 'offline branch',
      styles: List.filled(14, const CloudRichTextStyle()),
    );
    final unsentDelta = sent.removeLast();
    expect(unsentDelta.peer, owner);

    sent.clear();
    expect(await ownerService.compactDocument(id), isNotNull);
    final transition = CloudDocumentFrame.decode(sent.single.json)!;
    expect(await editorService.ingest(owner, transition.encode()), isFalse);
    expect(
      (await editorService.loadRichText(id))!.snapshot.text,
      'offline branch',
      reason: 'the local branch must remain intact rather than be overwritten',
    );
  });

  test(
    'fresh member adopts from a compacted root without old history',
    () async {
      final owner = _id(1);
      final viewer = _id(3);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final sent = <({NodeId peer, String documentId, String json})>[];
      final ownerService = _service(
        self: owner,
        store: await _openStore(FakeHvContainer()),
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        random: Random(501),
      );
      final viewerStore = await _openStore(FakeHvContainer());
      final viewerService = _service(
        self: viewer,
        store: viewerStore,
        envelopes: envelopes,
        sent: sent,
        random: Random(502),
      );
      final id = (await ownerService.createDocument())!.documentId;
      final empty = (await ownerService.loadRichText(id))!;
      await ownerService.saveRichText(
        id,
        base: empty.snapshot,
        text: 'compacted invite',
        styles: List.filled(16, const CloudRichTextStyle()),
      );
      expect(await ownerService.compactDocument(id), isNotNull);
      sent.clear();
      expect(
        await ownerService.grant(id, viewer, CloudDocumentRole.viewer),
        isNotNull,
      );
      final invite = CloudDocumentFrame.decode(sent.single.json)!;
      expect(invite.root.generation, 1);
      expect(invite.root.baseEpoch, 0);
      expect(invite.controls.single.seq, 0);
      expect(
        invite.operations.length,
        2,
        reason: 'compaction checkpoint + grant checkpoint',
      );
      expect(await viewerService.ingest(owner, invite.encode()), isTrue);
      expect(await viewerService.adopt(id), isTrue);
      final state = (await viewerService.loadRichText(id))!;
      expect(state.snapshot.text, 'compacted invite');
      expect(state.localRole, CloudDocumentRole.viewer);
      final stored = (await viewerStore.load(id))!;
      expect(
        stored.localEpochKeys.keys,
        [1],
        reason: 'fresh adopt must not acquire pre-compaction epoch keys',
      );
      stored.wipeLocalEpochKeys();
    },
  );

  test(
    'shared folder: add/list/remove files replicate to a granted member',
    () async {
      final owner = _id(1);
      final editor = _id(2);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final ownerStore = await _openStore(FakeHvContainer());
      final editorStore = await _openStore(FakeHvContainer());
      final sent = <({NodeId peer, String documentId, String json})>[];
      final ownerService = _service(
        self: owner,
        store: ownerStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(owner, 1),
        acceptedContact: (peer) async => peer == editor,
        random: Random(303),
      );
      final editorService = _service(
        self: editor,
        store: editorStore,
        envelopes: envelopes,
        sent: sent,
        signer: _Signer(editor, 2),
        random: Random(304),
      );

      final documentId = (await ownerService.createDocument(
        kind: CloudDocumentKind.fileCollection,
        codec: cloudFileCollectionCodecV1,
      ))!.documentId;
      expect(await ownerService.loadSharedFolder(documentId), isEmpty);

      final cidA = 'a' * 64;
      final cidB = 'b' * 64;
      expect(
        await ownerService.addSharedFolderFile(
          documentId,
          name: 'a.bin',
          contentId: cidA,
          size: 10,
          mime: 'application/octet-stream',
        ),
        isNotNull,
      );
      expect(
        await ownerService.addSharedFolderFile(
          documentId,
          name: 'b.txt',
          contentId: cidB,
          size: 4,
          path: 'sub',
        ),
        isNotNull,
      );
      final files = (await ownerService.loadSharedFolder(documentId))!;
      expect(files.map((f) => f.contentId).toSet(), {cidA, cidB});
      expect(files.firstWhere((f) => f.contentId == cidB).path, 'sub');

      // Grant an editor; the file list replicates to them.
      sent.clear();
      expect(
        await ownerService.grant(documentId, editor, CloudDocumentRole.editor),
        isNotNull,
      );
      final invite = CloudDocumentFrame.decode(sent.removeLast().json)!;
      expect(await editorService.ingest(owner, invite.encode()), isTrue);
      expect(await editorService.adopt(documentId), isTrue);
      final editorFiles = (await editorService.loadSharedFolder(documentId))!;
      expect(editorFiles.map((f) => f.contentId).toSet(), {cidA, cidB});

      // Remove one file; the owner's list drops it (the row is tombstoned).
      final entryA = files.firstWhere((f) => f.contentId == cidA).id;
      expect(
        await ownerService.removeSharedFolderFile(documentId, entryA),
        isNotNull,
      );
      final afterRemoval = (await ownerService.loadSharedFolder(documentId))!;
      expect(afterRemoval.map((f) => f.contentId), [cidB]);

      // Revoking the editor rotates the epoch but the metadata stays readable.
      expect(await ownerService.revoke(documentId, editor), isNotNull);
      final revokedState = (await ownerService.listDocuments()).single;
      expect(revokedState.currentEpoch, greaterThan(0));
      expect(
        (await ownerService.loadSharedFolder(
          documentId,
        ))!.map((f) => f.contentId),
        [cidB],
      );
    },
  );

  test(
    'shared folder member content: host/download/servable/instant revoke',
    () async {
      final owner = _id(1);
      final editor = _id(2);
      final envelopes = CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      );
      final ownerStore = await _openStore(FakeHvContainer());
      final editorStore = await _openStore(FakeHvContainer());
      final sent = <({NodeId peer, String documentId, String json})>[];
      final net = _MemberNet();
      var ownerWall = DateTime.utc(2030);
      var ownerElapsed = Duration.zero;
      const fixtureLease = Duration(seconds: 1);
      final ownerFiles = _MemberStorage();
      final editorFiles = _MemberStorage();
      CloudDocumentReplicationService build({
        required NodeId self,
        required CloudDocumentStore store,
        required _MemberStorage files,
        required int slot,
        required CloudDocumentSigner signer,
        CloudDocumentAcceptedContact? acceptedContact,
        required int seed,
        _MemberNetDevice? netDevice,
      }) => CloudDocumentReplicationService(
        localNodeId: self,
        ourCertVersion: 0,
        store: store,
        envelopes: envelopes,
        sendFrame: (peer, documentId, json) async {
          sent.add((peer: peer, documentId: documentId, json: json));
        },
        signer: signer,
        acceptedContact: acceptedContact,
        random: Random(seed),
        verifyRoot: (_) => true,
        verifyControl: (_) => true,
        verifyOperation: (_) => true,
        verifyQuiescenceAck: (_) => true,
        now: self == owner ? () => ownerWall : () => DateTime.utc(2020),
        elapsed: self == owner ? () => ownerElapsed : null,
        memberHostLifetime: self == owner
            ? fixtureLease
            : const Duration(days: 30),
        // Per-device binding view: a shared fake would let a hosting member
        // derive an appId it cannot actually bind in production.
        memberContentNetwork: netDevice ?? net.device(),
        memberContentStorage: files,
        memberProviderSlot: () async => slot,
        memberFetchTimeout: const Duration(milliseconds: 400),
      );

      final ownerService = build(
        self: owner,
        store: ownerStore,
        files: ownerFiles,
        slot: 0,
        signer: _Signer(owner, 1),
        acceptedContact: (peer) async => peer == editor,
        seed: 511,
      );
      final editorService = build(
        self: editor,
        store: editorStore,
        files: editorFiles,
        slot: 1,
        signer: _Signer(editor, 2),
        seed: 512,
      );
      addTearDown(ownerService.close);
      addTearDown(editorService.close);

      // Owner shares a real file: bytes + inline manifest.
      final documentId = (await ownerService.createDocument(
        kind: CloudDocumentKind.fileCollection,
        codec: cloudFileCollectionCodecV1,
      ))!.documentId;
      final bytes = Uint8List.fromList([
        for (var i = 0; i < 1500; i++) (i * 7) & 0xff,
      ]);
      final manifest = await ContentManifest.fromReader(
        name: 'shared.bin',
        size: bytes.length,
        readRange: (offset, length) async =>
            Uint8List.sublistView(bytes, offset, offset + length),
        pieceSize: 1024,
      );
      ownerFiles.files[manifest.contentId] = bytes;
      expect(
        await ownerService.addSharedFolderFile(
          documentId,
          name: 'shared.bin',
          contentId: manifest.contentId,
          size: bytes.length,
          mime: 'application/octet-stream',
          manifest: jsonEncode(manifest.toJson()),
        ),
        isNotNull,
      );

      // The owner hosts the folder under the epoch-derived identity.
      await ownerService.reconcileMemberHosting();
      var diag = ownerService.memberHostDiagnostics();
      expect(diag.keys, [documentId]);
      expect(diag[documentId]!.servable, [manifest.contentId]);
      final epochBeforeGrant = diag[documentId]!.epoch;
      expect(net.hostedSlots, [0], reason: 'constructor default applies');

      // Unexpected local receive termination must retire the stale host
      // and re-register the same authorized epoch after bounded backoff.
      final oldEndpoint = net.endpoints.last;
      await oldEndpoint.controller.close();
      await pumpEventQueue();
      expect(ownerService.memberHostDiagnostics(), isEmpty);
      final deadline = Stopwatch()..start();
      while (ownerService.memberHostDiagnostics().isEmpty &&
          deadline.elapsed < const Duration(seconds: 5)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(oldEndpoint.closed, isTrue);
      expect(net.endpoints.last, isNot(same(oldEndpoint)));
      expect(ownerService.memberHostDiagnostics()[documentId]!.epoch,
          epochBeforeGrant);


      // A second sovereign device of the SAME identity derives an identical
      // host seed and alias, so only the provider slot separates them. The
      // device list lives in GroupService, which is built after this service
      // and keeps it alive, so the slot arrives by installation rather than
      // construction — that late binding is what this asserts.
      net.hostedSlots.clear();
      ownerService.memberProviderSlot = () async => 3;
      await ownerService.reconcileMemberHosting();
      expect(
        net.hostedSlots,
        isEmpty,
        reason: 'an unchanged epoch must not re-register the host',
      );

      // Grant the editor; adoption gives them metadata + the new epoch key.
      sent.clear();
      expect(
        await ownerService.grant(documentId, editor, CloudDocumentRole.editor),
        isNotNull,
      );
      final invite = CloudDocumentFrame.decode(sent.removeLast().json)!;
      expect(await editorService.ingest(owner, invite.encode()), isTrue);
      expect(await editorService.adopt(documentId), isTrue);
      final entry = (await editorService.loadSharedFolder(documentId))!.single;
      expect(entry.manifest, isNotNull);
      expect(
        await editorService.isSharedFileLocal(manifest.contentId),
        isFalse,
      );

      // The grant rotated the epoch — the owner re-keys to the new address.
      await ownerService.reconcileMemberHosting();
      diag = ownerService.memberHostDiagnostics();
      expect(diag[documentId]!.epoch, greaterThan(epochBeforeGrant));
      // Re-hosting reads the slot again, so the installed resolver wins over
      // the constructor's default from here on.
      expect(net.hostedSlots, [3]);

      // A local lease expiry is detected even without an edit or another
      // explicit reconcile. The current signed ACL is re-read and the same
      // endpoint is retained; unrelated calendar corrections do not decide
      // whether the service is allowed to keep running.
      // Let the edit-triggered debounce finish before testing the lease timer.
      await Future<void>.delayed(const Duration(milliseconds: 400));
      final beforeRenewal = net.hostedSlots.length;
      ownerWall = ownerWall.add(const Duration(days: 3650));
      ownerElapsed += fixtureLease;
      expect(
        ownerService.memberHostDiagnostics()[documentId]!.leaseRemainingMs,
        0,
      );
      final renewalWait = Stopwatch()..start();
      while ((ownerService
                      .memberHostDiagnostics()[documentId]
                      ?.leaseRemainingMs ??
                  0) ==
              0 &&
          renewalWait.elapsed < const Duration(seconds: 3)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(
        ownerService.memberHostDiagnostics()[documentId]!.leaseRemainingMs,
        fixtureLease.inMilliseconds,
      );
      expect(net.hostedSlots.length, beforeRenewal);

      // Member download over the member content path, verified end-to-end.
      final entered = Completer<void>(), release = Completer<void>();
      ownerFiles.beforeRead = () async {
        if (!entered.isCompleted) entered.complete();
        await release.future;
      };
      final beforeFetchHosts = net.hostedSlots.length;
      final firstDownload = editorService.downloadSharedFolderFile(documentId, entry.id);
      await entered.future.timeout(const Duration(seconds: 2));
      final secondDownload = editorService.downloadSharedFolderFile(documentId, entry.id);
      try {
        await pumpEventQueue();
        expect(net.hostedSlots.length, beforeFetchHosts + 1);
      } finally {
        ownerFiles.beforeRead = null;
        release.complete();
      }
      final fetched = await firstDownload;
      expect((await secondDownload)?.contentId, fetched?.contentId);
      expect(fetched, isNotNull);
      // ONE introduction point, which is what the layer below can give.
      //
      // This used to assert a SECOND one, on the reasoning that a host with
      // two relays could round-robin a fragmented chunk instead of paying
      // redundancy per fragment. The call that would have registered it could
      // not: `registerEphemeralOnionService` ZEROES the seed it is handed, so
      // the second call asked for an all-zero identity rather than this
      // service's, and the native side refuses one identity in a second slot
      // regardless (report27 X37). The assertion pinned a promise nothing
      // kept.
      expect(
        net.hostedSlots, isNotEmpty,
        reason: 'premise: the member fetch hosts a return endpoint',
      );
      expect(editorFiles.files[manifest.contentId], bytes);
      expect(editorFiles.files.containsKey('mf:${manifest.contentId}'), isTrue);
      // 1500 bytes over a 1 KiB piece size is two pieces, and each reached
      // storage on its own: adopting a shared file streams to disk instead of
      // assembling it, so a multi-GB one is bounded by disk rather than RAM.
      expect(manifest.pieceCount, 2);
      expect(editorFiles.piecesSeen[manifest.contentId], [0, 1]);
      expect(await editorService.isSharedFileLocal(manifest.contentId), isTrue);

      // The editor now holds the whole folder → it becomes a provider (slot 1).
      await editorService.reconcileMemberHosting();
      expect(editorService.memberHostDiagnostics()[documentId]!.servable, [
        manifest.contentId,
      ]);

      // A SECOND file the editor does not have makes its copy incomplete, and
      // an incomplete copy must stop serving. Every denial in the host is
      // silent, so a partial provider would answer both its own fetches and
      // other members' with nothing — the folder gets worse, not more
      // redundant. The owner, holding everything, keeps serving.
      final secondBytes = Uint8List.fromList([
        for (var i = 0; i < 900; i++) (i * 11) & 0xff,
      ]);
      final secondManifest = await ContentManifest.fromReader(
        name: 'second.bin',
        size: secondBytes.length,
        readRange: (offset, length) async =>
            Uint8List.sublistView(secondBytes, offset, offset + length),
        pieceSize: 1024,
      );
      ownerFiles.files[secondManifest.contentId] = secondBytes;
      sent.clear();
      expect(
        await ownerService.addSharedFolderFile(
          documentId,
          name: 'second.bin',
          contentId: secondManifest.contentId,
          size: secondBytes.length,
          mime: 'application/octet-stream',
          manifest: jsonEncode(secondManifest.toJson()),
        ),
        isNotNull,
      );
      expect(
        await editorService.ingest(
          owner,
          CloudDocumentFrame.decode(sent.removeLast().json)!.encode(),
        ),
        isTrue,
      );
      await editorService.reconcileMemberHosting();
      expect(
        editorService.memberHostDiagnostics(),
        isEmpty,
        reason: 'a member missing a file must not register as a provider',
      );
      await ownerService.reconcileMemberHosting();
      expect(
        ownerService.memberHostDiagnostics()[documentId]!.servable,
        containsAll([manifest.contentId, secondManifest.contentId]),
      );

      // Drop it again so the rest of the lifecycle runs on a single file.
      sent.clear();
      expect(
        await ownerService.removeSharedFolderFile(
          documentId,
          (await ownerService.loadSharedFolder(
            documentId,
          ))!.firstWhere((f) => f.contentId == secondManifest.contentId).id,
        ),
        isNotNull,
      );
      expect(
        await editorService.ingest(
          owner,
          CloudDocumentFrame.decode(sent.removeLast().json)!.encode(),
        ),
        isTrue,
      );
      await editorService.reconcileMemberHosting();
      expect(
        editorService.memberHostDiagnostics()[documentId]!.servable,
        [manifest.contentId],
        reason: 'complete again → serving again',
      );

      // Removing the row empties the servable set and tears the host down.
      final removed = await ownerService.removeSharedFolderFile(
        documentId,
        entry.id,
      );
      expect(removed, isNotNull);
      await ownerService.reconcileMemberHosting();
      expect(ownerService.memberHostDiagnostics(), isEmpty);

      // Re-add and re-host for the revoke stage.
      expect(
        await ownerService.addSharedFolderFile(
          documentId,
          name: 'shared.bin',
          contentId: manifest.contentId,
          size: bytes.length,
          manifest: jsonEncode(manifest.toJson()),
        ),
        isNotNull,
      );
      await ownerService.reconcileMemberHosting();
      expect(ownerService.memberHostDiagnostics()[documentId]!.servable, [
        manifest.contentId,
      ]);

      Future<
        ({
          _MemberNetEndpoint endpoint,
          Future<CloudFileEntry?> fetch,
          Completer<void> release,
        })
      >
      holdMemberRead(String entryId) async {
        editorFiles.files.clear();
        await editorService.reconcileMemberHosting();
        final endpoint = net.endpoints.lastWhere(
          (e) =>
              !e.closed &&
              e.endpointId == CloudCapabilityCodec.memberHostEndpointId,
        );
        final reading = Completer<void>();
        final release = Completer<void>();
        ownerFiles.beforeRead = () async {
          if (!reading.isCompleted) reading.complete();
          await release.future;
        };
        final fetch = editorService.downloadSharedFolderFile(
          documentId,
          entryId,
        );
        fetch.ignore();
        try {
          await reading.future.timeout(const Duration(seconds: 2));
        } catch (_) {
          release.complete();
          rethrow;
        }
        return (endpoint: endpoint, fetch: fetch, release: release);
      }

      // Revoke while an old-key request is already reading a chunk.
      final revoking = await holdMemberRead(entry.id);
      final beforeRevoke = revoking.endpoint.sentCount;
      try {
        expect(
          await ownerService
              .revoke(documentId, editor)
              .timeout(const Duration(seconds: 2)),
          isNotNull,
        );
        expect(ownerService.memberHostDiagnostics(), isEmpty);
        expect(revoking.endpoint.closed, isFalse);
      } finally {
        revoking.release.complete();
      }
      await ownerService.reconcileMemberHosting();
      expect(revoking.endpoint.closed, isTrue);
      expect(revoking.endpoint.sentCount, beforeRevoke);
      expect(await revoking.fetch, isNull);
      expect(editorFiles.files, isEmpty);

      // RE-GRANT after revoke. The revoked editor still holds the stale
      // bundle, and an invite used to be dropped outright whenever the
      // document existed locally — silently, because the frame handler acks a
      // rejected ingest so the sender stops retrying. Revoke was therefore
      // permanent: nothing could put the member back.
      sent.clear();
      expect(
        await ownerService.grant(documentId, editor, CloudDocumentRole.editor),
        isNotNull,
      );
      final reInvite = CloudDocumentFrame.decode(sent.removeLast().json)!;
      expect(
        await editorService.ingest(owner, reInvite.encode()),
        isTrue,
        reason:
            'a stale bundle that no longer admits us must not block re-entry',
      );
      expect(await editorService.adopt(documentId), isTrue);
      final regranted = (await editorService.loadSharedFolder(documentId))!;
      expect(regranted.map((f) => f.contentId), [manifest.contentId]);
      // Read the row id back rather than reusing `entry`: the remove/re-add
      // above minted a new row for the same content.
      final regrantedEntry = regranted.single;
      // ...and the restored access is real: the file downloads again over the
      // member path, on the epoch the re-grant rotated to.
      await ownerService.reconcileMemberHosting();
      expect(
        ownerService.memberHostDiagnostics()[documentId]?.servable,
        [manifest.contentId],
        reason: 'owner must be hosting again on the re-granted epoch',
      );
      expect(
        await editorService.downloadSharedFolderFile(
          documentId,
          regrantedEntry.id,
        ),
        isNotNull,
      );
      expect(editorFiles.files[manifest.contentId], bytes);

      // Replaying that same invite must NOT reinstall the document. Its epoch
      // no longer leads the local bundle, so it is refused at ingest and never
      // becomes pending — adopt saves a frame wholesale, so an active member's
      // state has to stay theirs.
      expect(await editorService.ingest(owner, reInvite.encode()), isFalse);
      expect(await editorService.adopt(documentId), isFalse);

      // A shutdown stops admission and joins a read before releasing its endpoint.
      final stopping = await holdMemberRead(regrantedEntry.id);
      final beforeClose = stopping.endpoint.sentCount;
      var closed = false;
      final closing = ownerService.close().then((_) => closed = true);
      try {
        await Future<void>.delayed(Duration.zero);
        expect(closed, isFalse);
        expect(stopping.endpoint.closed, isFalse);
      } finally {
        stopping.release.complete();
        await closing;
      }
      expect(stopping.endpoint.closed, isTrue);
      expect(stopping.endpoint.sentCount, beforeClose);
      expect(await stopping.fetch, isNull);

      // Restart: a fresh service over the same store re-hosts on reconcile.
      final restarted = build(
        self: owner,
        store: ownerStore,
        files: ownerFiles,
        slot: 0,
        signer: _Signer(owner, 1),
        seed: 513,
      );
      await restarted.reconcileMemberHosting();
      expect(restarted.memberHostDiagnostics()[documentId]!.servable, [
        manifest.contentId,
      ]);

      final retryFiles = _MemberStorage();
      final retrying = build(
        self: editor,
        store: editorStore,
        files: retryFiles,
        slot: 1,
        signer: _Signer(editor, 2),
        seed: 514,
      );
      addTearDown(retrying.close);
      final manifestId = 'mf:${manifest.contentId}';
      retryFiles.beforeStorePiece = (piece) async {
        if (piece == 1) throw StateError('download interrupted');
      };
      expect(
        await retrying.downloadSharedFolderFile(documentId, regrantedEntry.id),
        isNull,
      );
      expect(retryFiles.piecesSeen[manifest.contentId], [0]);
      expect(
        await retryFiles.readFileRange(
          manifest.contentId,
          0,
          manifest.pieceSize,
        ),
        bytes.sublist(0, manifest.pieceSize),
      );
      expect(await retrying.isSharedFileLocal(manifest.contentId), isFalse);

      // A cached piece with the correct length and wrong bytes must be fetched.
      retryFiles._partial[manifest.contentId]!.pieces[0]![0] ^= 0xff;
      expect(
        await retrying.downloadSharedFolderFile(documentId, regrantedEntry.id),
        isNull,
      );
      expect(retryFiles.piecesSeen[manifest.contentId], [0, 0]);
      expect(
        await retryFiles.readFileRange(
          manifest.contentId,
          0,
          manifest.pieceSize,
        ),
        bytes.sublist(0, manifest.pieceSize),
      );

      retryFiles.beforeStorePiece = null;
      retryFiles.beforeStore = (id) async {
        if (id == manifestId) throw StateError('manifest write failed');
      };
      final progressOnRetry = <int>[];
      expect(
        await retrying.downloadSharedFolderFile(
          documentId,
          regrantedEntry.id,
          onProgress: (received, _) => progressOnRetry.add(received),
        ),
        isNull,
      );
      final retryEndpoint = net.endpoints.lastWhere(
        (endpoint) =>
            endpoint.endpointId == CloudCapabilityCodec.memberReturnEndpointId,
      );
      expect(
        retryEndpoint.sentCount,
        2,
        reason: 'two chunks in the last piece',
      );
      expect(retryFiles.piecesSeen[manifest.contentId], [0, 0, 1]);
      expect(progressOnRetry, [manifest.pieceSize, bytes.length]);
      expect(retryFiles.files[manifest.contentId], bytes);
      expect(retryFiles.files, isNot(contains(manifestId)));
      expect(await retrying.isSharedFileLocal(manifest.contentId), isFalse);
      final endpointCount = net.endpoints.length;
      retryFiles.beforeStore = null;
      expect(
        await retrying.downloadSharedFolderFile(documentId, regrantedEntry.id),
        isNotNull,
      );
      expect(retryFiles.files, contains(manifestId));
      expect(await retrying.isSharedFileLocal(manifest.contentId), isTrue);
      expect(net.endpoints.length, endpointCount);

      // The completed payload also needs repair if caught while recovering its manifest.
      retryFiles.files.remove(manifestId);
      retryFiles.files[manifest.contentId]![0] ^= 0xff;
      expect(
        await retrying.downloadSharedFolderFile(documentId, regrantedEntry.id),
        isNotNull,
      );
      expect(retryFiles.files[manifest.contentId], bytes);
      expect(retryFiles.files, contains(manifestId));
      expect(net.endpoints.last.sentCount, 4);
      final endpointsAfterRepair = net.endpoints.length;

      final emptyDocument = (await retrying.createDocument(
        kind: CloudDocumentKind.fileCollection,
        codec: cloudFileCollectionCodecV1,
      ))!.documentId;
      final empty = ContentManifest.fromBytes('empty.bin', Uint8List(0));
      expect(
        await retrying.addSharedFolderFile(
          emptyDocument,
          name: empty.name,
          contentId: empty.contentId,
          size: 0,
          manifest: jsonEncode(empty.toJson()),
        ),
        isNotNull,
      );
      final emptyEntry = (await retrying.loadSharedFolder(
        emptyDocument,
      ))!.single;
      expect(
        await retrying.downloadSharedFolderFile(emptyDocument, emptyEntry.id),
        isNotNull,
      );
      expect(retryFiles.files[empty.contentId], isEmpty);
      expect(retryFiles.files, contains('mf:${empty.contentId}'));
      expect(net.endpoints.length, endpointsAfterRepair);

      final writing = Completer<void>();
      final finishWrite = Completer<void>();
      retryFiles.files.clear();
      retryFiles.beforeStore = (id) async {
        if (id != manifestId) return;
        writing.complete();
        await finishWrite.future;
      };
      final interrupted = retrying.downloadSharedFolderFile(
        documentId,
        regrantedEntry.id,
      );
      interrupted.ignore();
      Future<void>? receiverClose;
      try {
        await writing.future.timeout(const Duration(seconds: 2));
        var closedReceiver = false;
        receiverClose = retrying.close().then((_) {
          closedReceiver = true;
        });
        await Future<void>.delayed(Duration.zero);
        expect(closedReceiver, isFalse);
      } finally {
        finishWrite.complete();
        await (receiverClose ?? retrying.close());
      }
      expect(await interrupted, isNull);
      expect(retryFiles.files, contains(manifestId));
      expect(await retrying.loadCollection(documentId), isNull);

      final waiting = await holdMemberRead(regrantedEntry.id);
      final returnEndpoint = net.endpoints.lastWhere(
        (e) =>
            !e.closed &&
            e.endpointId == CloudCapabilityCodec.memberReturnEndpointId,
      );
      try {
        await editorService.close().timeout(const Duration(milliseconds: 350));
        expect(returnEndpoint.closed, isTrue);
        expect(
          await waiting.fetch.timeout(const Duration(milliseconds: 350)),
          isNull,
        );
      } finally {
        waiting.release.complete();
      }
      await restarted.close();
      await editorService.close();
    },
  );

  /// Instant revocation is what `_closeMemberHostFor` exists for, and a
  /// reconcile already in flight could undo it silently.
  ///
  /// The reconcile reads epoch N, then goes into `network.host` — an onion
  /// registration, seconds in production. A revoke lands inside that window:
  /// it saves epoch N+1 and tears the host down, finding NOTHING to tear down
  /// because the new host is not in the map yet. The reconcile then finishes
  /// and installs its host under the epoch-N key, and the member that was just
  /// revoked goes on pulling bytes until the debounced reconcile catches up —
  /// 300ms at best, and longer for as long as edits keep resetting it.
  ///
  /// The assertion is on the EPOCH rather than on the map being empty: the
  /// revoke schedules its own reconcile, and a host legitimately re-appearing
  /// under the NEW epoch is the correct outcome, not a failure.
  test('a revoke during host setup cannot install the revoked epoch', () async {
    final owner = _id(1);
    final first = _id(2);
    final second = _id(3);
    final envelopes = CloudDocumentEnvelopeService(
      LoopbackMailboxCrypto(senderForOpen: owner),
    );
    final store = await _openStore(FakeHvContainer());
    final net = _MemberNet();
    final files = _MemberStorage();
    final service = CloudDocumentReplicationService(
      localNodeId: owner,
      ourCertVersion: 0,
      store: store,
      envelopes: envelopes,
      sendFrame: (peer, documentId, json) async {},
      signer: _Signer(owner, 1),
      acceptedContact: (peer) async => peer == first || peer == second,
      random: Random(701),
      verifyRoot: (_) => true,
      verifyControl: (_) => true,
      verifyOperation: (_) => true,
      verifyQuiescenceAck: (_) => true,
      now: () => DateTime.fromMillisecondsSinceEpoch(9000),
      memberContentNetwork: net.device(),
      memberContentStorage: files,
      memberProviderSlot: () async => 0,
    );
    addTearDown(service.close);

    final documentId = (await service.createDocument(
      kind: CloudDocumentKind.fileCollection,
      codec: cloudFileCollectionCodecV1,
    ))!.documentId;
    final bytes = Uint8List.fromList([
      for (var i = 0; i < 1500; i++) (i * 7) & 0xff,
    ]);
    final manifest = await ContentManifest.fromReader(
      name: 'shared.bin',
      size: bytes.length,
      readRange: (offset, length) async =>
          Uint8List.sublistView(bytes, offset, offset + length),
      pieceSize: 1024,
    );
    files.files[manifest.contentId] = bytes;
    expect(
      await service.addSharedFolderFile(
        documentId,
        name: 'shared.bin',
        contentId: manifest.contentId,
        size: bytes.length,
        manifest: jsonEncode(manifest.toJson()),
      ),
      isNotNull,
    );
    expect(
      await service.grant(documentId, first, CloudDocumentRole.editor),
      isNotNull,
    );
    expect(
      await service.grant(documentId, second, CloudDocumentRole.editor),
      isNotNull,
    );

    // Revoking the first member rotates the epoch AND tears the host down, so
    // the next reconcile has to CREATE one — which is the path with the window
    // in it. A reconcile that only re-keys an existing host never calls
    // `network.host` and never races.
    expect(await service.revoke(documentId, first), isNotNull);
    expect(service.memberHostDiagnostics(), isEmpty);

    net.holdHost = Completer<void>();
    net.enteredHost = Completer<void>();
    final inFlight = service.reconcileMemberHosting();
    await net.enteredHost!.future.timeout(const Duration(seconds: 5));

    // Now inside `network.host` with a plan built on the current epoch. This
    // revoke rotates past it.
    final revokedEpoch = (await store.load(
      documentId,
    ))!.localEpochKeys.keys.reduce((a, b) => a > b ? a : b);
    expect(await service.revoke(documentId, second), isNotNull);

    net.holdHost!.complete();
    net.holdHost = null;
    await inFlight;

    final hosted = service.memberHostDiagnostics()[documentId];
    expect(
      hosted?.epoch,
      isNot(revokedEpoch),
      reason:
          'the reconcile installed a host under epoch $revokedEpoch after that '
          'epoch was revoked — the member removed by the revoke keeps its key '
          'and its address, and instant revocation was not instant',
    );
  });
}

/// In-memory member folder file store.
class _MemberStorage implements CloudMemberFolderStoragePort {
  final files = <String, Uint8List>{};
  Future<void> Function()? beforeRead;
  Future<void> Function(String id)? beforeStore;
  Future<void> Function(int index)? beforeStorePiece;

  @override
  Future<Uint8List?> readFileRange(
    String contentId,
    int offset,
    int length,
  ) async {
    if (beforeRead case final wait?) await wait();
    if (offset < 0 || length < 0) return null;
    final whole = files[contentId];
    if (whole != null) {
      if (offset + length > whole.length) return null;
      return Uint8List.sublistView(whole, offset, offset + length);
    }
    final partial = _partial[contentId];
    if (partial == null) return null;
    final start = offset % partial.pieceSize;
    final piece = partial.pieces[offset ~/ partial.pieceSize];
    if (piece == null || start + length > piece.length) {
      return null;
    }
    return Uint8List.sublistView(piece, start, start + length);
  }

  @override
  Future<bool> hasFile(String contentId) async => files.containsKey(contentId);

  @override
  Future<void> storeFile(
    String contentId,
    Uint8List bytes, {
    String? name,
  }) async {
    if (beforeStore case final wait?) await wait(contentId);
    files[contentId] = Uint8List.fromList(bytes);
  }

  /// Pieces seen per contentId, in arrival order — lets a test prove the fetch
  /// streamed rather than assembled.
  final piecesSeen = <String, List<int>>{};
  final _partial = <String, ({int pieceSize, Map<int, Uint8List> pieces})>{};

  @override
  Future<void> storeVerifiedFilePiece(
    ContentManifest manifest,
    int pieceIndex,
    Uint8List bytes, {
    String? name,
  }) async {
    final contentId = manifest.contentId;
    if (beforeStorePiece case final write?) await write(pieceIndex);
    (piecesSeen[contentId] ??= <int>[]).add(pieceIndex);
    final downloaded = files[contentId];
    if (downloaded != null) {
      final offset = pieceIndex * manifest.pieceSize;
      files[contentId] = Uint8List.fromList(downloaded)
        ..setRange(offset, offset + bytes.length, bytes);
      return;
    }
    final partial = _partial[contentId] ??= (
      pieceSize: manifest.pieceSize,
      pieces: <int, Uint8List>{},
    );
    final parts = partial.pieces;
    parts[pieceIndex] = Uint8List.fromList(bytes);
    if (parts.length != manifest.pieceCount) return;
    final whole = BytesBuilder(copy: false);
    for (var i = 0; i < manifest.pieceCount; i++) {
      whole.add(parts[i]!);
    }
    files[contentId] = whole.toBytes();
    _partial.remove(contentId);
  }
}

/// Shared in-process anonymous network: endpoints registered by any service
/// are routable from any other, keyed by (servicePublicKey, appId, endpoint).
/// Service keys use the REAL ed25519-from-seed derivation so the coordinator's
/// fail-closed identity check and the client's independent derivation agree.
class _MemberNet implements CloudCapabilityNetworkPort {
  final endpoints = <_MemberNetEndpoint>[];

  /// When set, `host` waits on it before returning — standing in for the
  /// seconds a real onion registration takes, which is the window a revoke can
  /// land in.
  Completer<void>? holdHost;

  /// Completes the first time `host` is entered while [holdHost] is set, so a
  /// test can wait for the reconcile to actually be INSIDE the call rather
  /// than guessing with a delay.
  Completer<void>? enteredHost;

  /// providerSlot of every host() call, in order. All devices of an identity
  /// derive the same seed and alias, so this is the only field that tells two
  /// of them apart on the wire.
  final hostedSlots = <int>[];

  static Uint8List _appIdFor(String alias) =>
      Uint8List.fromList(sha256.convert(utf8.encode('cap-app:$alias')).bytes);

  @override
  Future<CloudCapabilityEndpointPort> host({
    required Uint8List identitySeed,
    required String alias,
    required int endpointId,
    required int providerSlot,
    bool transient = false,
  }) async {
    hostedSlots.add(providerSlot);
    final hold = holdHost;
    if (hold != null) {
      final entered = enteredHost;
      if (entered != null && !entered.isCompleted) entered.complete();
      await hold.future;
    }
    final seed = Uint8List.fromList(identitySeed);
    identitySeed.fillRange(0, identitySeed.length, 0);
    final serviceKey = await CloudCapabilityCodec.onionServicePublicKeyFromSeed(
      seed,
    );
    final endpoint = _MemberNetEndpoint(
      serviceKey,
      _appIdFor(alias),
      endpointId,
      this,
    );
    endpoints.add(endpoint);
    return endpoint;
  }

  @override
  Future<Uint8List> capabilityAppId({
    required String alias,
    required int endpointId,
  }) async => _appIdFor(alias);

  /// A per-device view of the shared network.
  ///
  /// The real runtime binds an endpointId exclusively per node, and
  /// capabilityAppId — despite the name — BINDS to read the id back. A shared
  /// fake with no binding at all is more permissive than production, which is
  /// how "a member that hosts can never fetch" stayed invisible to tests.
  _MemberNetDevice device() => _MemberNetDevice(this);

  Future<void> route({
    required Uint8List servicePublicKey,
    required Uint8List targetAppId,
    required int targetEndpointId,
    required Uint8List data,
  }) async {
    bool same(List<int> a, List<int> b) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (a[i] != b[i]) return false;
      }
      return true;
    }

    for (final endpoint in endpoints) {
      if (!endpoint.closed &&
          same(endpoint.servicePublicKey, servicePublicKey) &&
          same(endpoint.appId, targetAppId) &&
          endpoint.endpointId == targetEndpointId) {
        scheduleMicrotask(() {
          if (!endpoint.closed) {
            endpoint.controller.add(Uint8List.fromList(data));
          }
        });
        return;
      }
    }
  }
}

/// One node's view of [_MemberNet], enforcing exclusive endpointId binding.
///
/// Routing stays shared (that IS the network); only the binding table is
/// per-device, which is what production does. capabilityAppId binds too, so it
/// collides with a host this device already runs — the exact constraint that
/// made a hosting member unable to fetch.
class _MemberNetDevice implements CloudCapabilityNetworkPort {
  _MemberNetDevice(this._net);
  final _MemberNet _net;
  final bound = <int>{};

  @override
  Future<CloudCapabilityEndpointPort> host({
    required Uint8List identitySeed,
    required String alias,
    required int endpointId,
    required int providerSlot,
    bool transient = false,
  }) async {
    if (!bound.add(endpointId)) {
      throw StateError('bind failed: endpoint $endpointId is already bound');
    }
    final endpoint = await _net.host(
      identitySeed: identitySeed,
      alias: alias,
      endpointId: endpointId,
      providerSlot: providerSlot,
      transient: transient,
    );
    return _UnbindingEndpoint(endpoint, () => bound.remove(endpointId));
  }

  @override
  Future<Uint8List> capabilityAppId({
    required String alias,
    required int endpointId,
  }) async {
    if (bound.contains(endpointId)) {
      throw StateError('bind failed: endpoint $endpointId is already bound');
    }
    return _net.capabilityAppId(alias: alias, endpointId: endpointId);
  }
}

/// Releases the device's binding when the endpoint closes.
class _UnbindingEndpoint implements CloudCapabilityEndpointPort {
  _UnbindingEndpoint(this._inner, this._release);
  final CloudCapabilityEndpointPort _inner;
  final void Function() _release;

  @override
  Uint8List get servicePublicKey => _inner.servicePublicKey;
  @override
  Uint8List get appId => _inner.appId;
  @override
  int get endpointId => _inner.endpointId;
  @override
  Stream<Uint8List> get messages => _inner.messages;

  @override
  Future<void> sendAnonymous({
    required Uint8List servicePublicKey,
    required Uint8List targetAppId,
    required int targetEndpointId,
    required Uint8List data,
  }) => _inner.sendAnonymous(
    servicePublicKey: servicePublicKey,
    targetAppId: targetAppId,
    targetEndpointId: targetEndpointId,
    data: data,
  );

  @override
  Future<void> close() async {
    _release();
    await _inner.close();
  }
}

class _MemberNetEndpoint implements CloudCapabilityEndpointPort {
  _MemberNetEndpoint(
    this.servicePublicKey,
    this.appId,
    this.endpointId,
    this._net,
  );

  @override
  final Uint8List servicePublicKey;
  @override
  final Uint8List appId;
  @override
  final int endpointId;
  final _MemberNet _net;
  final controller = StreamController<Uint8List>.broadcast();
  bool closed = false;
  int sentCount = 0;

  @override
  Stream<Uint8List> get messages => controller.stream;

  @override
  Future<void> sendAnonymous({
    required Uint8List servicePublicKey,
    required Uint8List targetAppId,
    required int targetEndpointId,
    required Uint8List data,
  }) {
    sentCount++;
    return _net.route(
      servicePublicKey: servicePublicKey,
      targetAppId: targetAppId,
      targetEndpointId: targetEndpointId,
      data: data,
    );
  }

  @override
  Future<void> close() async {
    closed = true;
    await controller.close();
  }
}

class _RefusedCompactionStore extends CloudDocumentStore {
  _RefusedCompactionStore(super.storage);

  bool refuseNextCompaction = false;
  int compactionAttempts = 0;

  @override
  Future<void> saveReplacing(
    CloudDocumentStoredBundle bundle, {
    required CloudDocumentStoredBundle? previous,
  }) async {
    if (previous != null && bundle.root.generation > previous.root.generation) {
      compactionAttempts++;
      if (refuseNextCompaction) {
        refuseNextCompaction = false;
        throw StateError('fixture compaction commit refused');
      }
    }
    await super.saveReplacing(bundle, previous: previous);
  }
}

class _HeldDocumentStore extends CloudDocumentStore {
  _HeldDocumentStore(super.storage);
  bool hold = false;
  final entered = Completer<void>(), release = Completer<void>();
  @override
  Future<CloudDocumentStoredBundle?> load(String documentId, {bool requireCurrent = false}) async {
    final value = await super.load(documentId, requireCurrent: requireCurrent);
    if (hold) {
      hold = false;
      entered.complete();
      await release.future;
    }
    return value;
  }
}

class _HeldCommitStore extends CloudDocumentStore {
  _HeldCommitStore(super.storage);
  final entered = Completer<void>(), release = Completer<void>();
  @override
  Future<void> saveReplacing(CloudDocumentStoredBundle bundle, {
    required CloudDocumentStoredBundle? previous,
  }) async {
    entered.complete();
    await release.future;
    return super.saveReplacing(bundle, previous: previous);
  }
}

class _HeldAdoptionStore extends CloudDocumentStore {
  _HeldAdoptionStore(super.storage);
  final entered = Completer<void>(), release = Completer<void>();

  @override
  Future<void> saveAdopting(
    CloudDocumentStoredBundle bundle, {
    required CloudDocumentStoredBundle? previous,
    required CloudDocumentPendingInvite invite,
  }) async {
    entered.complete();
    await release.future;
    return super.saveAdopting(bundle, previous: previous, invite: invite);
  }
}

class _RefusedInviteCleanupStore extends CloudDocumentStore {
  _RefusedInviteCleanupStore(super.storage);

  @override
  Future<void> removePendingInviteReplacing(
    CloudDocumentPendingInvite previous,
  ) async {
    throw StateError('fixture cleanup refused');
  }
}

class _PublicationFaultStorage extends HiddenVolumeStorage {
  _PublicationFaultStorage(FakeHvContainer container)
    : super(container.passwordOpener, keysOpener: container.keysOpener);
  bool refuseArchive = false;
  String? refuseSetting;

  @override
  Future<void> storeFile(
    String fileId,
    Uint8List bytes, {
    String? name,
    List<String> retireHints = const [],
  }) async {
    if (refuseArchive && fileId.startsWith('cloud.document.revocation.v1.')) {
      throw StateError('fixture archive refused');
    }
    await super.storeFile(fileId, bytes, name: name, retireHints: retireHints);
  }

  @override
  Future<void> putSetting(String key, String value) async {
    if (key == refuseSetting) throw StateError('fixture pointer refused');
    await super.putSetting(key, value);
  }
}

class _HeldMemberEditStore extends CloudDocumentStore {
  _HeldMemberEditStore(super.storage);
  final entered = Completer<void>(), release = Completer<void>();
  @override
  Future<void> saveMemberEdit(
    CloudDocumentStoredBundle bundle, {
    required CloudDocumentStoredBundle previous,
    required String? pendingRevision,
  }) async {
    entered.complete();
    await release.future;
    return super.saveMemberEdit(
      bundle,
      previous: previous,
      pendingRevision: pendingRevision,
    );
  }
}

class _DocumentRelayFixture {
  final ownerId = _id(1), leftId = _id(2), rightId = _id(3);
  final ownerContainer = FakeHvContainer();
  late HiddenVolumeStorage ownerStorage;
  final leftStorage = FakeHvContainer().storage();
  final rightStorage = FakeHvContainer().storage();
  late CloudDocumentStore ownerStore, leftStore, rightStore;
  late CloudDocumentEnvelopeService envelopes;
  late CloudDocumentReplicationService owner, left, right;
  final ownerSent = <({NodeId peer, String documentId, String json})>[];
  final leftSent = <({NodeId peer, String documentId, String json})>[];
  final rightSent = <({NodeId peer, String documentId, String json})>[];
  bool refuseRight = false, refuseOwner = false, leftDirectRight = false;
  void Function(NodeId)? onOwnerSend;
  late String id;

  static Future<_DocumentRelayFixture> open() async {
    final f = _DocumentRelayFixture();
    f.ownerStorage = f.ownerContainer.storage();
    await f.ownerStorage.open(password: 'pw', createIfMissing: true);
    await f.leftStorage.open(password: 'pw', createIfMissing: true);
    await f.rightStorage.open(password: 'pw', createIfMissing: true);
    f.envelopes = CloudDocumentEnvelopeService(
      LoopbackMailboxCrypto(senderForOpen: f.ownerId),
    );
    f.leftStore = CloudDocumentStore(f.leftStorage);
    f.rightStore = CloudDocumentStore(f.rightStorage);
    f._attachOwner();
    f.left = _service(
      self: f.leftId,
      store: f.leftStore,
      envelopes: f.envelopes,
      sent: f.leftSent,
      signer: _Signer(f.leftId, 2),
      random: Random(222),
      acceptedContact: (peer) async =>
          peer == f.ownerId || (peer == f.rightId && f.leftDirectRight),
      frameSender: (peer, id, json) async {
        if (peer == f.ownerId && f.refuseOwner) {
          throw StateError('fixture owner route full');
        }
        f.leftSent.add((peer: peer, documentId: id, json: json));
      },
    );
    f.right = _service(
      self: f.rightId,
      store: f.rightStore,
      envelopes: f.envelopes,
      sent: f.rightSent,
      signer: _Signer(f.rightId, 3),
      random: Random(223),
      acceptedContact: (peer) async =>
          peer == f.ownerId || (peer == f.leftId && f.leftDirectRight),
    );
    f.id = (await f.owner.createDocument())!.documentId;
    await f.owner.grant(f.id, f.leftId, CloudDocumentRole.editor);
    expect(
      await f.left.ingest(f.ownerId, f.ownerSent.removeLast().json),
      isTrue,
    );
    expect(await f.left.adopt(f.id), isTrue);
    await f.owner.grant(f.id, f.rightId, CloudDocumentRole.editor);
    for (final row in f.ownerSent) {
      final recipient = row.peer == f.leftId ? f.left : f.right;
      expect(await recipient.ingest(f.ownerId, row.json), isTrue);
    }
    expect(await f.right.adopt(f.id), isTrue);
    f.ownerSent.clear();
    return f;
  }

  void _attachOwner() {
    ownerStore = CloudDocumentStore(ownerStorage);
    owner = _service(
      self: ownerId,
      store: ownerStore,
      envelopes: envelopes,
      sent: ownerSent,
      signer: _Signer(ownerId, 1),
      random: Random(221),
      acceptedContact: (peer) async => peer == leftId || peer == rightId,
      frameSender: (peer, id, json) async {
        if (peer == rightId && refuseRight) {
          throw StateError('fixture member route full');
        }
        ownerSent.add((peer: peer, documentId: id, json: json));
        onOwnerSend?.call(peer);
      },
    );
  }

  Future<void> restartOwner() async {
    await owner.close();
    await ownerStorage.close();
    ownerStorage = ownerContainer.storage();
    await ownerStorage.open(password: 'pw');
    _attachOwner();
  }

  Future<void> close() async {
    await owner.close();
    await left.close();
    await right.close();
    await ownerStorage.close();
    await leftStorage.close();
    await rightStorage.close();
  }
}
