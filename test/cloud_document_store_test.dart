import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/domain/cloud_document_replication.dart';
import 'package:xveil/domain/cloud_document.dart';
import 'package:xveil/domain/cloud_document_envelope.dart';
import 'package:xveil/domain/cloud_document_payload.dart';
import 'package:xveil/state/cloud_document_store.dart';

import 'support/fake_hv_container.dart';

String _hash(int byte) => List.filled(
  32,
  byte,
).map((value) => value.toRadixString(16).padLeft(2, '0')).join();

NodeId _id(int byte) => NodeId.fromHex(_hash(byte));

CloudDocumentStoredBundle _bundle({int operationCount = 0, int keyByte = 7, int documentByte = 10}) {
  final key = Uint8List.fromList(List.filled(32, keyByte));
  final commitment = cloudDocumentEpochKeyCommitment(
    documentId: _id(documentByte),
    epoch: 0,
    key: key,
  );
  final envelope = CloudDocumentEpochEnvelopeBundle(
    documentId: _id(documentByte),
    epoch: 0,
    keyCommitment: commitment,
    envelopes: [
      CloudDocumentRecipientEnvelope(
        recipient: _id(1),
        sealed: Uint8List.fromList([1, 2, 3, 4]),
      ),
    ],
  );
  final root = CloudDocumentRoot(
    documentId: _id(documentByte),
    owner: _id(1),
    ownerPubKey: Uint8List.fromList(List.filled(32, 1)),
    kind: CloudDocumentKind.note,
    codec: 'xveil.note.rga.v1',
    epochKeyCommitment: commitment,
    epochEnvelopeHash: envelope.bundleHash,
    controlLogRoot: _hash(42),
    createdAtMs: 1000,
    signature: Uint8List.fromList(List.filled(64, 1)),
  );
  final payloads = [
    for (var index = 0; index < operationCount; index++)
      CloudDocumentEncryptedPayload(
        documentId: root.documentId,
        membershipEpoch: 0,
        operationId: _hash(100 + index),
        nonce: Uint8List.fromList(List.filled(12, index)),
        cipherText: Uint8List.fromList([index & 0xff]),
        mac: Uint8List.fromList(List.filled(16, index + 1)),
      ),
  ];
  return CloudDocumentStoredBundle(
    root: root,
    controls: const [],
    operations: [
      for (var index = 0; index < operationCount; index++)
        CloudDocumentOperation(
          documentId: root.documentId,
          membershipEpoch: 0,
          author: root.owner,
          seq: index,
          prevAuthorHash: index == 0 ? '' : _hash(30 + index),
          operationId: _hash(100 + index),
          parentOperationIds: const [],
          opType: 'insert',
          payloadHash: payloads[index].payloadHash,
          createdAtMs: 2000 + index,
          authorPubKey: Uint8List.fromList(List.filled(32, 1)),
          signature: Uint8List.fromList(List.filled(64, 1)),
        ),
    ],
    envelopes: [envelope],
    localEpochKeys: {0: key},
    payloads: payloads,
  );
}

void main() {
  test(
    'provisional snapshot is not an invitation or adoptable storage revision',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      final store = CloudDocumentStore(storage);
      final bundle = _bundle();
      final id = bundle.root.documentId.hex;
      final provisional = CloudDocumentPendingInvite(
        sender: bundle.root.owner,
        receivedAtMs: 1,
        awaitingInvite: true,
        frame: CloudDocumentFrame(
          kind: CloudDocumentFrameKind.snapshot,
          root: bundle.root,
          controls: bundle.controls,
          operations: bundle.operations,
          envelopes: bundle.envelopes,
          payloads: bundle.payloads,
        ),
      );
      expect(
        CloudDocumentPendingInvite.fromJson(provisional.toJson())!.actionable,
        isFalse,
      );
      expect(
        CloudDocumentPendingInvite.fromJson(
          provisional.toJson()..remove('awaitingInvite'),
        ),
        isNull,
      );
      expect(
        CloudDocumentPendingInvite.fromJson(
          provisional.toJson()..['withdrawn'] = true,
        ),
        isNull,
      );
      await store.savePendingInviteReplacing(provisional, previous: null);
      final loaded = (await store.loadPendingInvite(id, requireCurrent: true))!;
      expect(loaded.awaitingInvite, isTrue);
      expect(loaded.frame.kind, CloudDocumentFrameKind.snapshot);
      expect(loaded.storageRevision, isNotNull);
      await expectLater(
        store.saveAdopting(bundle, previous: null, invite: loaded),
        throwsA(isA<CloudDocumentRevisionChanged>()),
      );
      expect(await store.load(id), isNull);
    },
  );

  test(
    'pending invitation revision protects replacement, removal and adoption',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      final store = CloudDocumentStore(storage);
      final bundle = _bundle();
      final id = bundle.root.documentId.hex;
      final frame = CloudDocumentFrame(
        kind: CloudDocumentFrameKind.invite,
        root: bundle.root,
        controls: bundle.controls,
        operations: bundle.operations,
        envelopes: bundle.envelopes,
        payloads: bundle.payloads,
      );
      final first = CloudDocumentPendingInvite(
        sender: bundle.root.owner,
        receivedAtMs: 1,
        frame: frame,
      );
      await store.savePendingInviteReplacing(first, previous: null);
      final stale = (await store.loadPendingInvite(id))!;
      final newer = CloudDocumentPendingInvite(
        sender: bundle.root.owner,
        receivedAtMs: 2,
        frame: frame,
      );
      await store.savePendingInviteReplacing(newer, previous: stale);
      final current = (await store.loadPendingInvite(id))!;
      expect(current.storageRevision, isNot(stale.storageRevision));
      await expectLater(
        store.savePendingInviteReplacing(first, previous: stale),
        throwsA(isA<CloudDocumentRevisionChanged>()),
      );
      await expectLater(
        store.removePendingInviteReplacing(stale),
        throwsA(isA<CloudDocumentRevisionChanged>()),
      );
      await expectLater(
        store.saveAdopting(bundle, previous: null, invite: stale),
        throwsA(isA<CloudDocumentRevisionChanged>()),
      );
      expect(await store.load(id), isNull);
      expect((await store.loadPendingInvite(id))!.receivedAtMs, 2);
      await store.saveAdopting(bundle, previous: null, invite: current);
      expect(await store.load(id), isNotNull);
      await store.removePendingInviteReplacing(current);
      expect(await store.loadPendingInvite(id), isNull);
    },
  );

  test(
    'publication receipt is revision-bound and retains recovery slot',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      final store = CloudDocumentStore(storage);
      final pending = {
        _id(2).hex: CloudDocumentFrameKind.invite,
        _id(3).hex: CloudDocumentFrameKind.delta,
      };
      final first = _bundle().withPendingPublications(pending);
      final id = first.root.documentId.hex;
      await store.save(first);
      final older = (await store.load(id))!;
      await store.save(
        _bundle(operationCount: 1).withPendingPublications(pending),
      );
      final key = 'cloud.document.v1.$id';
      final active = await storage.getSetting('$key.active');
      final other = active == 'a' ? 'b' : 'a';
      final predecessor = await storage.loadFile('$key.$other');
      await expectLater(
        store.markPublicationsQueued(older, {_id(2).hex}),
        throwsA(isA<CloudDocumentRevisionChanged>()),
      );
      final current = (await store.load(id))!;
      expect(current.pendingPublications, pending);
      await store.markPublicationsQueued(current, {_id(2).hex});
      final after = (await store.load(id))!;
      expect(after.pendingPublications, {
        _id(3).hex: CloudDocumentFrameKind.delta,
      });
      await store.markPublicationsQueued(after, {_id(3).hex});
      expect((await store.load(id))!.pendingPublications, isEmpty);
      expect(await storage.getSetting('$key.active'), active);
      expect(await storage.loadFile('$key.$other'), predecessor);
      await storage.putSetting('$key.published', 'malformed receipt');
      expect((await store.load(id))!.pendingPublications, pending);
      older.wipeLocalEpochKeys();
      current.wipeLocalEpochKeys();
      after.wipeLocalEpochKeys();
    },
  );

  test(
    'deniable document bundle survives restart beyond setting-record size',
    () async {
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final store = CloudDocumentStore(storage);
      final bundle = _bundle(operationCount: 80);
      expect(
        utf8.encode(jsonEncode(bundle.toJson())).length,
        greaterThan(4096),
      );

      await store.save(bundle);
      expect(await store.listDocumentIds(), [bundle.root.documentId.hex]);
      final loaded = await store.load(bundle.root.documentId.hex);
      expect(loaded, isNotNull);
      expect(loaded!.operations.length, 80);
      expect(loaded.localEpochKeys[0], bundle.localEpochKeys[0]);
      await storage.close();

      final reopened = container.storage();
      await reopened.open(password: 'pw');
      final afterRestart = CloudDocumentStore(reopened);
      final loadedAgain = await afterRestart.load(bundle.root.documentId.hex);
      expect(loadedAgain, isNotNull);
      expect(loadedAgain!.operations.length, 80);
      expect(await afterRestart.listDocumentIds(), [
        bundle.root.documentId.hex,
      ]);
      loadedAgain.wipeLocalEpochKeys();
      expect(loadedAgain.localEpochKeys[0], everyElement(0));
      await reopened.close();
    },
  );

  test(
    'corrupt active document and index slots fall back to prior generation',
    () async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final store = CloudDocumentStore(storage);
      final first = _bundle();
      final second = _bundle(operationCount: 20);
      await store.save(first);
      await store.save(second);
      expect(
        (await store.load(first.root.documentId.hex))!.operations.length,
        20,
      );

      final documentKey = 'cloud.document.v1.${first.root.documentId.hex}';
      final activeDocument = await storage.getSetting('$documentKey.active');
      await storage.storeFile(
        '$documentKey.$activeDocument',
        Uint8List.fromList(utf8.encode('{}')),
        name: 'cloud-document-log',
      );
      final fallback = await store.load(first.root.documentId.hex);
      expect(fallback, isNotNull);
      expect(fallback!.operations, isEmpty);

      const indexKey = 'cloud.documents.index.v1';
      final activeIndex = await storage.getSetting('$indexKey.active');
      await storage.storeFile(
        '$indexKey.$activeIndex',
        Uint8List.fromList(utf8.encode('{}')),
        name: 'cloud-document-log',
      );
      expect(await store.listDocumentIds(), [first.root.documentId.hex]);
      await storage.close();
    },
  );

  test('unreadable active generation is recoverable but cannot be overwritten', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    addTearDown(storage.close);
    final store = CloudDocumentStore(storage);
    final bundle = _bundle();
    final id = bundle.root.documentId.hex;
    await store.save(bundle);
    await store.save(_bundle(operationCount: 2));
    final key = 'cloud.document.v1.$id';
    final active = (await storage.getSetting('$key.active'))!;
    final other = active == 'a' ? 'b' : 'a';
    final saved = await storage.loadFile('$key.$other');
    await storage.storeFile('$key.$active', Uint8List.fromList([0xff]));
    final fallback = (await store.load(id))!;
    expect(fallback.recovered, isTrue);
    expect(fallback.operations, isEmpty);
    await expectLater(store.load(id, requireCurrent: true),
        throwsA(isA<CloudDocumentMetadataUnreadable>()));
    await expectLater(store.save(_bundle(operationCount: 1)),
        throwsA(isA<CloudDocumentMetadataUnreadable>()));
    expect(await storage.loadFile('$key.$other'), saved);
    expect(await storage.getSetting('$key.active'), active);
    expect(await storage.getSetting('cloud.documents.pending.v1'), isEmpty);
    fallback.wipeLocalEpochKeys();
  });

  test('unreadable index or pending marker is not a writable empty index', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    addTearDown(storage.close);
    final store = CloudDocumentStore(storage);
    final first = _bundle();
    final second = _bundle(documentByte: 11);
    await store.save(first);
    await store.save(second);
    const key = 'cloud.documents.index.v1';
    final active = (await storage.getSetting('$key.active'))!;
    final other = active == 'a' ? 'b' : 'a';
    final predecessor = await storage.loadFile('$key.$other');
    final current = await storage.loadFile('$key.$active');
    await storage.storeFile('$key.$active', Uint8List.fromList([0xff]));
    expect(await store.listDocumentIds(), [first.root.documentId.hex]);
    expect((await store.documentIndexSnapshot()).recovered, isTrue);
    expect(await store.currentDocumentIndexReadable(), isFalse);
    await expectLater(store.save(_bundle(documentByte: 12)),
        throwsA(isA<CloudDocumentMetadataUnreadable>()));
    expect(await storage.loadFile('$key.$other'), predecessor);
    await storage.storeFile('$key.$other', Uint8List.fromList([0xff]));
    await expectLater(store.listDocumentIds(), throwsA(isA<CloudDocumentMetadataUnreadable>()));
    await storage.storeFile('$key.$active', current!);
    await storage.putSetting('cloud.documents.pending.v1', 'unreadable');
    await expectLater(store.save(_bundle(documentByte: 12)),
        throwsA(isA<CloudDocumentMetadataUnreadable>()));
    expect(await storage.getSetting('cloud.documents.pending.v1'), 'unreadable');
  });

  test('stores sharing one storage serialize the document index', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    addTearDown(storage.close);
    final first = _bundle();
    final second = _bundle(documentByte: 11);
    await Future.wait([
      CloudDocumentStore(storage).save(first),
      CloudDocumentStore(storage).save(second),
    ]);
    expect(await CloudDocumentStore(storage).listDocumentIds(),
        [first.root.documentId.hex, second.root.documentId.hex]);
  });

  test('a stale saved revision cannot overwrite another store commit', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    addTearDown(storage.close);
    final first = CloudDocumentStore(storage);
    final second = CloudDocumentStore(storage);
    final id = _bundle().root.documentId.hex;
    await first.saveReplacing(_bundle(), previous: null);
    final stale = (await first.load(id, requireCurrent: true))!;
    expect(stale.storageRevision, isNotNull);
    await second.saveReplacing(_bundle(operationCount: 2), previous: stale);
    final current = (await second.load(id, requireCurrent: true))!;
    expect(current.storageRevision, isNot(stale.storageRevision));
    await expectLater(first.saveReplacing(_bundle(operationCount: 1), previous: stale),
        throwsA(isA<CloudDocumentRevisionChanged>()));
    await expectLater(first.saveReplacing(_bundle(), previous: null),
        throwsA(isA<CloudDocumentRevisionChanged>()));
    final after = (await first.load(id, requireCurrent: true))!;
    expect(after.operations, hasLength(2));
    expect(after.storageRevision, current.storageRevision);
    stale.wipeLocalEpochKeys();
    current.wipeLocalEpochKeys();
    after.wipeLocalEpochKeys();
  });

  test('lost slot and pointer acknowledgements confirm exact durable data', () async {
    final storage = _FaultStorage();
    await storage.open(password: 'pw', createIfMissing: true);
    addTearDown(storage.close);
    final bundle = _bundle();
    final id = bundle.root.documentId.hex;
    final key = 'cloud.document.v1.$id';
    storage.lostFileAck = '$key.a';
    storage.lostSettingAck = '$key.active';
    final store = CloudDocumentStore(storage);
    await store.save(bundle);
    expect(await storage.getSetting('$key.active'), 'a');
    expect(await store.listDocumentIds(), [id]);
    expect((await store.load(id, requireCurrent: true))!.recovered, isFalse);
  });

  test('retired invite and freeze stay absent when file cleanup fails', () async {
    final storage = _FaultStorage();
    await storage.open(password: 'pw', createIfMissing: true);
    addTearDown(storage.close);
    final bundle = _bundle();
    final id = bundle.root.documentId.hex;
    final store = CloudDocumentStore(storage);
    final invite = CloudDocumentPendingInvite(
      sender: bundle.root.owner, receivedAtMs: 1,
      frame: CloudDocumentFrame(kind: CloudDocumentFrameKind.invite,
        root: bundle.root, controls: bundle.controls, operations: bundle.operations,
        envelopes: bundle.envelopes, payloads: bundle.payloads),
    );
    await store.savePendingInvite(invite);
    await storage.putSetting('cloud.document.invites.pending.v1', id);
    final freeze = CloudDocumentQuiescenceFreezeRecord(documentId: id,
      rootHash: _hash(20), stateHash: _hash(21), roundId: _hash(22),
      expiresAtMs: 2000);
    await store.saveQuiescenceFreeze(freeze);
    storage.refuseDelete = true;
    await store.removePendingInvite(id);
    await store.removeQuiescenceFreeze(id);
    final reopened = CloudDocumentStore(storage);
    expect(await reopened.listPendingInviteIds(), isEmpty);
    expect(await reopened.loadPendingInvite(id), isNull);
    expect(await reopened.loadQuiescenceFreeze(id), isNull);
    expect(await storage.hasFile('cloud.document.invite.v1.$id.a'), isTrue);
    expect(await storage.hasFile('cloud.document.quiescence.v1.$id.a'), isTrue);
  });

  test(
    'interrupted index publication cannot lose a prior committed document',
    () async {
      final storage = _FaultStorage();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      final store = CloudDocumentStore(storage);
      final first = _bundle(documentByte: 20);
      final second = _bundle(documentByte: 21);
      final third = _bundle(documentByte: 22);
      await store.save(first);
      storage.refuseSetting = 'cloud.documents.index.v1.active';
      // The second document is committed and remains discoverable through the marker.
      await store.save(second);
      expect(await store.listDocumentIds(), [
        first.root.documentId.hex,
        second.root.documentId.hex,
      ]);
      expect(
        await storage.getSetting('cloud.documents.pending.v1'),
        second.root.documentId.hex,
      );
      // A different document must not consume that marker before the prior
      // orphan is indexed; simulating another failed index write leaves it intact.
      await expectLater(store.save(third), throwsStateError);
      expect(
        await storage.getSetting('cloud.documents.pending.v1'),
        second.root.documentId.hex,
      );
      expect(await store.listDocumentIds(), [
        first.root.documentId.hex,
        second.root.documentId.hex,
      ]);
      storage.refuseSetting = null;
      await store.save(third);
      expect(await store.listDocumentIds(), [
        first.root.documentId.hex,
        second.root.documentId.hex,
        third.root.documentId.hex,
      ]);
    },
  );

  test(
    'interrupted invite index cannot lose the preceding pending offer',
    () async {
      final storage = _FaultStorage();
      await storage.open(password: 'pw', createIfMissing: true);
      addTearDown(storage.close);
      final store = CloudDocumentStore(storage);
      CloudDocumentPendingInvite offer(int byte) {
        final bundle = _bundle(documentByte: byte);
        return CloudDocumentPendingInvite(
          sender: bundle.root.owner,
          receivedAtMs: byte,
          frame: CloudDocumentFrame(
            kind: CloudDocumentFrameKind.invite,
            root: bundle.root,
            controls: bundle.controls,
            operations: bundle.operations,
            envelopes: bundle.envelopes,
            payloads: bundle.payloads,
          ),
        );
      }

      final first = offer(20), second = offer(21), third = offer(22);
      await store.savePendingInvite(first);
      storage.refuseSetting = 'cloud.document.invites.index.v1.active';
      await expectLater(store.savePendingInvite(second), throwsStateError);
      expect(await store.listPendingInviteIds(), [
        first.frame.root.documentId.hex,
        second.frame.root.documentId.hex,
      ]);
      await expectLater(store.savePendingInvite(third), throwsStateError);
      expect(
        await storage.getSetting('cloud.document.invites.pending.v1'),
        second.frame.root.documentId.hex,
      );
      expect(await store.listPendingInviteIds(), [
        first.frame.root.documentId.hex,
        second.frame.root.documentId.hex,
      ]);
      storage.refuseSetting = null;
      await store.savePendingInvite(third);
      expect(await store.listPendingInviteIds(), [
        first.frame.root.documentId.hex,
        second.frame.root.documentId.hex,
        third.frame.root.documentId.hex,
      ]);
    },
  );

  test('pending marker recovers a fully written pre-index document', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final bundle = _bundle(operationCount: 3);
    final id = bundle.root.documentId.hex;
    final documentKey = 'cloud.document.v1.$id';
    await storage.putSetting('cloud.documents.pending.v1', id);
    await storage.storeFile(
      '$documentKey.a',
      Uint8List.fromList(utf8.encode(jsonEncode(bundle.toJson()))),
      name: 'cloud-document-log',
    );
    await storage.putSetting('$documentKey.active', 'a');

    final store = CloudDocumentStore(storage);
    expect(await store.listDocumentIds(), [id]);
    expect((await store.load(id))!.operations.length, 3);

    // The next serialized write folds the recovered id into the durable index
    // and clears the one-slot pending journal.
    await store.save(bundle);
    expect(await storage.getSetting('cloud.documents.pending.v1'), isEmpty);
    expect(await store.listDocumentIds(), [id]);
    await storage.close();
  });

  test('wrong local epoch key is rejected before persistence', () async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final valid = _bundle();
    final invalid = CloudDocumentStoredBundle(
      root: valid.root,
      controls: valid.controls,
      operations: valid.operations,
      envelopes: valid.envelopes,
      localEpochKeys: {0: Uint8List.fromList(List.filled(32, 99))},
      payloads: valid.payloads,
    );
    expect(invalid.isStructurallyValid, isFalse);
    await expectLater(
      CloudDocumentStore(storage).save(invalid),
      throwsArgumentError,
    );
    expect(
      await storage.hasFile('cloud.document.v1.${valid.root.documentId.hex}.a'),
      isFalse,
    );
    await storage.close();
  });

  test(
    'versioned compacted root survives A/B persistence and restart',
    () async {
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final legacy = _bundle();
      final root = CloudDocumentRoot(
        version: 2,
        documentId: legacy.root.documentId,
        owner: legacy.root.owner,
        ownerPubKey: legacy.root.ownerPubKey,
        kind: legacy.root.kind,
        codec: legacy.root.codec,
        epochKeyCommitment: legacy.root.epochKeyCommitment,
        epochEnvelopeHash: legacy.root.epochEnvelopeHash,
        controlLogRoot: legacy.root.controlLogRoot,
        createdAtMs: legacy.root.createdAtMs,
        signature: legacy.root.signature,
        generation: 1,
        predecessorRootHash: legacy.root.recordHash,
        baseEpoch: 0,
        baseMembers: {legacy.root.owner.hex: CloudDocumentRole.owner},
        baseAuthorFrontier: const {},
        baseControlSeq: -1,
        baseControlHash: legacy.root.controlLogRoot,
      );
      final compacted = CloudDocumentStoredBundle(
        root: root,
        controls: const [],
        operations: const [],
        envelopes: legacy.envelopes,
        localEpochKeys: legacy.localEpochKeys,
      );
      expect(compacted.isStructurallyValid, isTrue);
      await CloudDocumentStore(storage).save(compacted);
      await storage.close();

      final reopened = container.storage();
      await reopened.open(password: 'pw');
      final loaded = await CloudDocumentStore(
        reopened,
      ).load(root.documentId.hex);
      expect(loaded, isNotNull);
      expect(loaded!.root.version, 2);
      expect(loaded.root.generation, 1);
      expect(loaded.root.predecessorRootHash, legacy.root.recordHash);
      expect(loaded.root.baseMembers, root.baseMembers);
      loaded.wipeLocalEpochKeys();
      await reopened.close();
    },
  );

  test(
    'quiescence freeze is bounded, durable and explicitly removable',
    () async {
      final container = FakeHvContainer();
      final storage = container.storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final store = CloudDocumentStore(storage);
      final freeze = CloudDocumentQuiescenceFreezeRecord(
        documentId: _hash(10),
        rootHash: _hash(20),
        stateHash: _hash(21),
        roundId: _hash(22),
        expiresAtMs: 12345,
      );
      await store.saveQuiescenceFreeze(freeze);
      expect(
        (await store.loadQuiescenceFreeze(freeze.documentId))!.roundId,
        _hash(22),
      );
      await storage.close();

      final reopened = container.storage();
      await reopened.open(password: 'pw');
      final restarted = CloudDocumentStore(reopened);
      expect(
        (await restarted.loadQuiescenceFreeze(freeze.documentId))!.stateHash,
        _hash(21),
      );
      await restarted.removeQuiescenceFreeze(freeze.documentId);
      expect(await restarted.loadQuiescenceFreeze(freeze.documentId), isNull);
      await expectLater(
        restarted.saveQuiescenceFreeze(
          CloudDocumentQuiescenceFreezeRecord(
            documentId: 'bad',
            rootHash: freeze.rootHash,
            stateHash: freeze.stateHash,
            roundId: freeze.roundId,
            expiresAtMs: freeze.expiresAtMs,
          ),
        ),
        throwsArgumentError,
      );
      await reopened.close();
    },
  );
}

class _FaultStorage extends HiddenVolumeStorage {
  _FaultStorage() : super(({required password, required create}) => FakeKvLogStore());
  String? lostFileAck, lostSettingAck, refuseSetting;
  bool refuseDelete = false;

  @override
  Future<void> storeFile(String fileId, Uint8List bytes, {
    String? name, List<String> retireHints = const [],
  }) async {
    await super.storeFile(fileId, bytes, name: name, retireHints: retireHints);
    if (lostFileAck == fileId) {
      lostFileAck = null;
      throw StateError('fixture lost file acknowledgement');
    }
  }
  @override
  Future<void> putSetting(String key, String value) async {
    if (key == refuseSetting) throw StateError('fixture pointer refused');
    await super.putSetting(key, value);
    if (lostSettingAck == key) {
      lostSettingAck = null;
      throw StateError('fixture lost setting acknowledgement');
    }
  }
  @override
  Future<void> deleteStoredFile(String fileId) async {
    if (refuseDelete) throw StateError('fixture cleanup refused');
    await super.deleteStoredFile(fileId);
  }
}
