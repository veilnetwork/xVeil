import 'package:xveil/features/chat/browser_call_page.dart';
import 'package:uuid/uuid.dart';
import 'package:xveil/domain/browser_call_signal.dart';
import 'package:xveil/domain/cloud_collection_crdt.dart';
import 'package:xveil/domain/cloud_document.dart';
import 'package:xveil/domain/cloud_document_replication.dart';
import 'package:xveil/domain/cloud_document_payload.dart';
import 'package:xveil/domain/cloud_rich_text_crdt.dart';
import 'package:xveil/state/cloud_document_crypto.dart';
import 'package:xveil/state/cloud_document_store.dart';
import 'package:xveil/state/cloud_document_replication_service.dart';
import 'package:xveil/state/cloud_document_envelope_service.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:xveil/state/group_service.dart';
import 'package:xveil/state/group_epoch_service.dart';
import 'package:xveil/domain/group_message.dart';
import 'package:xveil/domain/group_payload.dart';
import 'dart:math';
import 'package:xveil/domain/space_channel.dart';
import 'package:xveil/domain/space_moderation.dart';
import 'dart:convert';
import 'package:xveil/domain/group.dart';
import 'package:xveil/state/group_crypto.dart';
import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/core/log.dart';
import 'package:xveil/data/identity/veil_identity.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/hv_native.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/data/transport/veil_native.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/data/transport/device_link_invite.dart';
import 'package:xveil/domain/device_sync.dart';
import 'package:xveil/crypto/blake3.dart';
import 'package:xveil/state/messaging_core.dart';
import 'package:xveil/state/ratchet_persistence.dart';

Future<void> until(String stage, Future<bool> Function() check) async {
  final watch = Stopwatch()..start();
  while (!await check()) {
    if (watch.elapsed.inSeconds > 35) throw TimeoutException(stage);
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  stdout.writeln('PASS $stage');
}

void main() {
  final env = Platform.environment;
  test(
    'Chrome WASM and native xVeil via stock loopback Veil',
    () async {
      final path = env['VEIL_FFI_DYLIB']!;
      expect(ensureVeilClientLoaded(dylibPath: path), isTrue);
      expect(ensureHiddenVolumeLoaded(), isTrue);
      final root = await Directory.systemTemp.createTemp('browser-pair-');
      final previous = devLogDirectoryOverride;
      devLogDirectoryOverride = root.path;
      addTearDown(() async {
        devLogDirectoryOverride = previous;
        await root.delete(recursive: true);
      });
      final storage = HiddenVolumeStorage.async(
        workerSpaceOpener('${root.path}/store.hv'),
      );
      addTearDown(storage.close);
      expect(
        await storage.open(
          password: 'browser-pair-test',
          createIfMissing: true,
        ),
        isTrue,
      );
      final port = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final number = port.port;
      port.close();
      final phrase = veilGeneratePhrase()!;
      final stack = await RealVeilStack.startDeniable(
        storage: storage,
        runtimeDirBase: '${root.path}/runtime',
        lib: DynamicLibrary.open(path),
        listenPort: number,
        identityPhrase: phrase,
        useBundledSeeds: false,
        meetingPoints: const [],
        bootstrapPeers: [
          BootstrapPeerCfg(
            transport: 'ws://127.0.0.1:18088/ws',
            publicKey: env['PAIR_PK']!,
            nonce: env['PAIR_NONCE']!,
          ),
        ],
      );
      addTearDown(stack.dispose);
      final transport = stack.transport as VeilFlutterTransport;
      final id = stack.myInvite.nodeId;
      final messaging = MessagingService(transport, storage, anonymous: false)
        ..ratchet = ratchetPersistenceFor(stack, storage)
        ..selfIdentityHex = () async => id.hex;
      final tap = transport.messages().listen(
        (m) => stdout.writeln(
          'native inbound ${WireEnvelope.decode(m.payload).kind} ${m.provenance}',
        ),
      );
      addTearDown(tap.cancel);
      messaging.start();
      addTearDown(messaging.dispose);
      await until(
        'native connected',
        () async => (await transport.peers()).any((p) => p.isActive),
      );
      final rtc = File('${root.path}/rtc.html');
      await rtc.writeAsString(
        browserCallPage(
          await File('browser/src/rtc-wire.js').readAsString(),
          await File('browser/src/web-calls.js').readAsString(),
        ),
      );
      final process = await Process.start(
        'node',
        ['test/chrome.js'],
        workingDirectory: 'browser',
        environment: {
          'PAIR_RTC': rtc.path,
          'PAIR_LINKED_NOTE': '1',
          'PAIR_COLLECTIONS': '1',
          'PAIR_TARGET': id.hex,
          'PAIR_INVITE': stack.myInvite.toUri(),
          'PAIR_ID': '${root.path}/browser-id',
          'VEIL_NATIVE_TEST': '1',
        },
      );
      final done = process.exitCode;
      process.stdout.transform(systemEncoding.decoder).listen(stdout.write);
      process.stderr.transform(systemEncoding.decoder).listen(stdout.write);
      addTearDown(() async {
        process.kill();
        await done;
      });
      final target = File('${root.path}/browser-id');
      await until(
        'browser published',
        () async => await target.exists() && await target.length() == 64,
      );
      final peer = NodeId.fromHex(await target.readAsString());
      final invite = BootstrapInvite.parse(
        await File('${target.path}.invite').readAsString(),
      );
      expect(invite.nodeId, peer);
      expect(invite.transport, isNull);
      expect(invite.nonce, isEmpty);
      await until(
        'invitation',
        () async =>
            (await storage.getContact(peer))?.status ==
            ContactStatus.pendingIncoming,
      );
      await messaging.acceptContact(peer);
      await until(
        'browser text',
        () async => (await storage.loadMessages(peer.hex)).any(
          (m) =>
              m.body == 'Hello from Chrome' &&
              m.direction == MessageDirection.incoming,
        ),
      );
      final signals = <BrowserCallSignal>[];
      final callEvents = messaging.browserCalls.listen((event) {
        if (event.peer == peer) signals.add(event.signal);
      });
      Future<void> signal(String id, String kind, {String? token}) async {
        final frame = BrowserCallSignal.tryParse(
          jsonEncode({
            'v': 1,
            'id': id,
            'k': kind,
            'token': ?token,
            if (kind == 'ring') 'video': true,
          }),
        )!;
        expect(
          await messaging.sendBrowserCallSignal(
            peer,
            frame,
            allows: () async => true,
            isCurrent: () => true,
          ),
          isTrue,
        );
      }

      await messaging.sendText(peer, 'Hello from native');
      await until('browser ring', () async => signals.isNotEmpty);
      final ring = signals.removeAt(0);
      expect(ring.kind, 'ring');
      expect(ring.video, isFalse);
      final proof = const Uuid().v4();
      await signal(ring.id, 'check', token: proof);
      await until(
        'browser freshness',
        () async => signals.any(
          (s) => s.kind == 'live' && s.id == ring.id && s.token == proof,
        ),
      );
      await signal(ring.id, 'end', token: proof);

      expect(
        (await storage.loadMessages(
          peer.hex,
        )).where((m) => m.body == 'Hello from Chrome'),
        hasLength(1),
        reason: 'Retrying after receipt loss must not duplicate the chat row',
      );
      await until(
        'delivery receipt',
        () async => (await storage.loadMessages(peer.hex)).any(
          (m) =>
              m.body == 'Hello from native' &&
              m.status == MessageStatus.delivered,
        ),
      );
      final messageId = (await storage.loadMessages(
        peer.hex,
      )).firstWhere((m) => m.body == 'Hello from native').id;
      await until(
        'browser reaction',
        () async =>
            (await messaging.loadReactions(peer.hex))[messageId]?[peer.hex] ==
            '🔥',
      );
      expect(
        await messaging.hasLiveBrowserCallPeer(
          peer,
          video: true,
          allows: () async => true,
          isCurrent: () => true,
        ),
        isTrue,
        reason: 'detect the open browser without confirming a visible ring',
      );
      stdout.writeln('PASS automatic browser call selection');
      final outgoing = const Uuid().v4();
      await signal(outgoing, 'ring');
      await until(
        'browser challenge',
        () async => signals.any((s) => s.kind == 'check' && s.id == outgoing),
      );
      final challenge = signals
          .firstWhere((s) => s.kind == 'check' && s.id == outgoing)
          .token!;
      await signal(outgoing, 'live', token: challenge);
      await until(
        'browser decline',
        () async => signals.any(
          (s) => s.kind == 'end' && s.id == outgoing && s.token == challenge,
        ),
      );
      // Bridge the bundled WebView document through the native transport.
      // No test packet is forwarded directly to the other browser context.
      signals.clear();
      var incoming = 0, outgoingFrame = 0;
      String? mediaId;
      await until('native WebRTC media', () async {
        final next = File('${rtc.path}.from$outgoingFrame');
        if (await next.exists()) {
          final frame = BrowserCallSignal.tryParse(await next.readAsString())!;
          mediaId ??= frame.id;
          expect(frame.id, mediaId);
          expect(
            await messaging.sendBrowserCallSignal(
              peer,
              frame,
              allows: () async => true,
              isCurrent: () => true,
            ),
            isTrue,
          );
          outgoingFrame++;
        }
        while (signals.isNotEmpty) {
          final frame = signals.removeAt(0);
          if (frame.id != mediaId) continue;
          final temp = await File(
            '${rtc.path}.writing',
          ).writeAsString(frame.body);
          await temp.rename('${rtc.path}.to${incoming++}');
        }
        return File('${rtc.path}.done').exists();
      });
      expect(mediaId, isNotNull);
      await callEvents.cancel();
      expect(
        (await storage.loadMessages(peer.hex)).any(
          (m) =>
              m.body.contains(ring.id) ||
              m.body.contains(outgoing) ||
              m.body.contains(mediaId!),
        ),
        isFalse,
      );
      await messaging.sendReaction(peer, messageId, '👍');
      await until(
        'browser reaction removal',
        () async =>
            (await messaging.loadReactions(peer.hex))[messageId]?[peer.hex] ==
            null,
      );
      await messaging.sendReaction(peer, messageId, '');
      final sample = Uint8List.fromList(List.generate(131072, (i) => i % 256));
      await until('browser file', () async {
        for (final m in await storage.loadMessages(peer.hex)) {
          if (m.fileName == 'browser.bin' && m.fileId != null) {
            expect(await storage.loadFile(m.fileId!), orderedEquals(sample));
            return true;
          }
        }
        return false;
      });
      await messaging.sendFile(peer, sample, 'native.bin');
      await until(
        'file receipt',
        () async => (await storage.loadMessages(peer.hex)).any(
          (m) =>
              m.fileName == 'native.bin' && m.status == MessageStatus.delivered,
        ),
      );
      final large = Uint8List.fromList(List.generate(280017, (i) => i % 251));
      await messaging.sendFile(peer, large, 'native-large.bin');
      String? cid;
      await until('browser manifest', () async {
        for (final m in await storage.loadMessages(peer.hex)) {
          if (m.fileName == 'browser-large.bin') {
            cid = m.fileContentId ?? m.fileId;
          }
        }
        return cid != null;
      });
      if (!await storage.hasFile(cid!)) {
        await messaging.downloadContent(peer, cid!);
      }
      await until(
        'verified browser content',
        () async => storage.hasFile(cid!),
      );
      expect(await storage.loadFile(cid!), orderedEquals(large));
      final identity = (await storage.loadNodeConfig())!;
      final genesis = EmbeddedNode.signMessage(
        identity,
        Uint8List.fromList([1]),
        lib: DynamicLibrary.open(path),
      ).publicKey;
      final deltas = <String>[];
      NodeId? linkedDevice;
      final groups = GroupService(
        storage,
        NativeGroupSigner(
          identityToml: identity,
          selfId: id,
          selfPubKey: genesis,
          lib: DynamicLibrary.open(path),
        ),
        epochService: GroupEpochService(transport.mailboxCrypto()),
        grantContentServe: messaging.grantGroupContentServe,
        retainContentGrants: messaging.retainGroupContentGrants,
        sendContentRequest: messaging.sendGroupContentRequest,
        startContentPullFromAny: (holders, cid) async =>
            await messaging.downloadGroupContentFromAny(holders, cid) !=
            ContentDownloadResult.noOffer,
        send: (dst, gid, json) async {
          if (dst == linkedDevice) {
            await messaging.sendGroupSnapshot(dst, gid.hex, json);
          }
          if (dst == peer) {
            final frame = jsonDecode(json);
            if (frame['mid'] == gid.hex ||
                frame['cke'] != null ||
                frame['p'] != null) {
              deltas.add(json);
            }
          }
        },
      );
      addTearDown(groups.dispose);
      var ownerDoc = await stack.refreshSovereignDocument(storage);
      var cold = false;
      Uint8List? firstDocument;
      addTearDown(
        registerIdentityDocumentLookup(
          (who) => who == id
              ? ownerDoc
              : cold && who == peer
              ? firstDocument
              : groups.peerDocument(who),
        ),
      );
      await until(
        'browser ready for note',
        () => File('${target.path}.note').exists(),
      );
      final signer = NativeCloudDocumentSigner(
        identityToml: identity,
        selfId: id,
        lib: DynamicLibrary.open(path),
      );
      final service = CloudDocumentEnvelopeService(transport.mailboxCrypto());
      final did = NodeId.fromHex('d' * 64);
      final ts = DateTime.now().millisecondsSinceEpoch;
      final initial = await service.sealEpoch(
        documentId: did,
        epoch: 0,
        epochKey: Uint8List(32),
        recipients: [id],
      );
      final noteRoot = signer.signRoot(
        CloudDocumentRoot(
          documentId: did,
          owner: id,
          ownerPubKey: Uint8List(32),
          kind: CloudDocumentKind.note,
          codec: cloudRichTextCodecV1,
          epochKeyCommitment: initial.keyCommitment,
          epochEnvelopeHash: initial.bundleHash,
          controlLogRoot: 'a' * 64,
          createdAtMs: ts,
          signature: Uint8List(64),
        ),
      );
      final noteKey = Uint8List.fromList(List.generate(32, (i) => i + 1));
      final shared = await service.sealEpoch(
        documentId: did,
        epoch: 1,
        epochKey: noteKey,
        recipients: [id, peer],
      );
      final original = CloudDocumentOperation(
        documentId: did,
        membershipEpoch: 0,
        author: id,
        seq: 0,
        prevAuthorHash: '',
        operationId: '9' * 64,
        parentOperationIds: [],
        opType: cloudRichTextOperationType,
        payloadHash: 'f' * 64,
        createdAtMs: ts,
        authorPubKey: Uint8List(32),
        signature: Uint8List(64),
      );
      final originalPayload = await encryptCloudDocumentPayload(
        operation: original,
        clearText: CloudRichTextEdit.insert(
          afterAtomId: null,
          text: 'Заметка из xVeil 🔒',
        ).encode(),
        epochKey: Uint8List(32),
      );
      final originalEdit = signer.signOperation(
        original.withPayloadHash(originalPayload.payloadHash),
      );
      final noteGrant = signer.signControl(
        CloudDocumentControlEntry(
          documentId: did,
          author: id,
          seq: 0,
          prevControlHash: noteRoot.baseControlHash,
          controlId: 'b' * 64,
          membershipEpoch: 0,
          nextEpoch: 1,
          op: CloudDocumentControlOp.grant,
          target: peer,
          role: CloudDocumentRole.editor,
          epochKeyCommitment: shared.keyCommitment,
          epochEnvelopeHash: shared.bundleHash,
          closedEpochFrontier: {
            id.hex: CloudDocumentAuthorHead(
              seq: 0,
              hash: originalEdit.recordHash,
            ),
          },
          createdAtMs: ts + 1,
          authorPubKey: Uint8List(32),
          signature: Uint8List(64),
        ),
      );
      final unsigned = CloudDocumentOperation(
        documentId: did,
        membershipEpoch: 1,
        author: id,
        seq: 1,
        prevAuthorHash: originalEdit.recordHash,
        operationId: 'e' * 64,
        parentOperationIds: [originalEdit.operationId],
        opType: cloudRichTextOperationType,
        payloadHash: 'f' * 64,
        createdAtMs: ts + 2,
        authorPubKey: Uint8List(32),
        signature: Uint8List(64),
      );
      final payload = await encryptCloudDocumentPayload(
        operation: unsigned,
        clearText: CloudRichTextEdit.checkpoint(
          styles: List.filled(
            'Заметка из xVeil 🔒'.runes.length,
            const CloudRichTextStyle(),
          ),
          text: 'Заметка из xVeil 🔒',
        ).encode(),
        epochKey: noteKey,
      );
      final operation = signer.signOperation(
        unsigned.withPayloadHash(payload.payloadHash),
      );
      final noteInvite = CloudDocumentFrame(
        kind: CloudDocumentFrameKind.invite,
        root: noteRoot,
        controls: [noteGrant],
        operations: [originalEdit, operation],
        envelopes: [initial, shared],
        payloads: [originalPayload, payload],
      );
      Future<bool> pendingNote(String wire) async {
        final hash = crypto.sha256.convert(
          utf8.encode(
            'xveil.replication.cloud-document.v1\u0000${did.hex}\u0000$wire',
          ),
        );
        final tid = 'doc:${did.hex}:$hash:${peer.hex}';
        return (await storage.pendingOutboxFrames()).any(
          (f) => f.frameId == tid || f.frameId.startsWith('docc:$tid:'),
        );
      }

      final update = CloudDocumentOperation(
        documentId: did,
        membershipEpoch: 1,
        author: id,
        seq: 2,
        prevAuthorHash: operation.recordHash,
        operationId: '6' * 64,
        parentOperationIds: [operation.operationId],
        opType: cloudRichTextOperationType,
        payloadHash: 'f' * 64,
        createdAtMs: ts + 3,
        authorPubKey: Uint8List(32),
        signature: Uint8List(64),
      );
      final edit = await encryptCloudDocumentPayload(
        operation: update,
        clearText: CloudRichTextEdit.insert(
          afterAtomId:
              '${operation.operationId}:${'Заметка из xVeil 🔒'.runes.length - 1}',
          text: ' + правка',
        ).encode(),
        epochKey: noteKey,
      );
      final signedEdit = signer.signOperation(
        update.withPayloadHash(edit.payloadHash),
      );
      final deltaNote = CloudDocumentFrame(
        kind: CloudDocumentFrameKind.delta,
        root: noteRoot,
        controls: noteInvite.controls,
        operations: [...noteInvite.operations, signedEdit],
        envelopes: noteInvite.envelopes,
        payloads: [...noteInvite.payloads, edit],
      );
      payload.cipherText.first ^= 1;
      final library = DynamicLibrary.open(path);
      expect(verifyCloudDocumentRoot(noteRoot, lib: library), isTrue);
      expect(
        verifyCloudDocumentRoot(
          noteRoot,
          lib: library,
          publicationTime: () => (interval: null),
        ),
        isFalse,
      );
      expect(verifyCloudDocumentControl(noteGrant, lib: library), isTrue);
      expect(verifyCloudDocumentOperation(signedEdit, lib: library), isTrue);
      expect(
        verifyCloudDocumentOperation(
          signedEdit.withSignature(Uint8List(64), signedEdit.authorPubKey),
          lib: library,
        ),
        isFalse,
      );
      final store = CloudDocumentStore(storage);
      expect(identityDocumentFor(peer), isNull);
      final replication = CloudDocumentReplicationService(
        localNodeId: id,
        ourCertVersion: 1,
        store: store,
        envelopes: service,
        signer: signer,
        sendFrame: (_, _, _) async {},
        verifyRoot: (r) => verifyCloudDocumentRoot(r, lib: library),
        verifyControl: (c) => verifyCloudDocumentControl(c, lib: library),
        verifyOperation: (o) => verifyCloudDocumentOperation(o, lib: library),
      )..learnEditorDocument = groups.learnEditorDocument;
      addTearDown(replication.close);
      CloudDocumentFrame? browserDelta;
      messaging.onCloudDocumentFrame = (from, wire) async {
        final update = CloudDocumentFrame.decode(wire);
        if (from != peer ||
            update == null ||
            update.root.recordHash != noteRoot.recordHash ||
            update.kind != CloudDocumentFrameKind.delta ||
            update.operations.length != 4) {
          return false;
        }
        final bad = jsonDecode(wire);
        bad['editorDocument'] = base64Encode(ownerDoc!);
        if (await replication.ingest(from, jsonEncode(bad)) ||
            identityDocumentFor(peer) != null) {
          return false;
        }
        if (!await replication.ingest(from, wire)) return false;
        browserDelta = update;
        return true;
      };
      final damagedNote = noteInvite.encode();
      payload.cipherText.first ^= 1;
      await store.save(
        CloudDocumentStoredBundle(
          root: noteRoot,
          controls: deltaNote.controls,
          operations: deltaNote.operations,
          envelopes: deltaNote.envelopes,
          payloads: deltaNote.payloads,
          localEpochKeys: {0: Uint8List(32), 1: Uint8List.fromList(noteKey)},
        ),
      );
      await messaging.sendCloudDocumentFrame(peer, did.hex, damagedNote);
      await messaging.sendCloudDocumentFrame(peer, did.hex, deltaNote.encode());
      await until(
        'provisional note update committed',
        () async => !await pendingNote(deltaNote.encode()),
      );
      await File('${target.path}.deltaStored').writeAsString('ok');
      await until(
        'damaged note rejected',
        () => File('${target.path}.checkedNote').exists(),
      );
      expect(await pendingNote(damagedNote), isTrue);
      await messaging.sendCloudDocumentFrame(
        peer,
        did.hex,
        noteInvite.encode(),
      );
      await until(
        'delayed invitation acknowledged',
        () async => !await pendingNote(noteInvite.encode()),
      );
      await until(
        'note opened',
        () => File('${target.path}.noteOpened').exists(),
      );
      final closed = await service.sealEpoch(
        documentId: did,
        epoch: 2,
        epochKey: Uint8List.fromList(List.filled(32, 42)),
        recipients: [id],
      );
      await until('browser note delta', () async => browserDelta != null);
      final received = browserDelta!;
      expect(
        identityDocumentFor(peer),
        orderedEquals(received.editorDocument!),
      );
      final persisted = (await store.load(did.hex, requireCurrent: true))!;
      expect(persisted.operations, hasLength(4));
      persisted.wipeLocalEpochKeys();
      final folded = foldCloudDocumentLog(
        root: received.root,
        controls: received.controls,
        operations: received.operations,
        verifyRoot: (r) => verifyCloudDocumentRoot(r, lib: library),
        verifyControl: (c) => verifyCloudDocumentControl(c, lib: library),
        verifyOperation: (o) => verifyCloudDocumentOperation(o, lib: library),
      );
      expect(folded.acceptedOperations, hasLength(4));
      final browserRow = folded.acceptedOperations.singleWhere(
        (o) => o.author == peer,
      );
      final decoded = await decryptCloudDocumentPayload(
        operation: browserRow,
        payload: received.payloads.singleWhere(
          (p) => p.operationId == browserRow.operationId,
        ),
        epochKey: noteKey,
      );
      expect(CloudRichTextEdit.decode(decoded)!.text, '\nИз браузера');
      expect(browserRow.parentOperationIds, [signedEdit.operationId]);
      final parallel = CloudDocumentOperation(
        documentId: did,
        membershipEpoch: 1,
        author: id,
        seq: 3,
        prevAuthorHash: signedEdit.recordHash,
        operationId: '7' * 64,
        parentOperationIds: [signedEdit.operationId],
        opType: cloudRichTextOperationType,
        payloadHash: 'f' * 64,
        createdAtMs: ts + 4,
        authorPubKey: Uint8List(32),
        signature: Uint8List(64),
      );
      final extra = await encryptCloudDocumentPayload(
        operation: parallel,
        clearText: CloudRichTextEdit.insert(
          afterAtomId:
              '${signedEdit.operationId}:${' + правка'.runes.length - 1}',
          text: ' + ещё',
        ).encode(),
        epochKey: noteKey,
      );
      final signedExtra = signer.signOperation(
        parallel.withPayloadHash(extra.payloadHash),
      );
      // The owner created this change without seeing the editor's row.
      final partial = CloudDocumentFrame(
        kind: CloudDocumentFrameKind.delta,
        root: noteRoot,
        controls: [],
        operations: [signedExtra],
        envelopes: [],
        payloads: [extra],
      );
      await messaging.sendCloudDocumentFrame(peer, did.hex, partial.encode());
      await until(
        'concurrent note update persisted',
        () => File('${target.path}.mergedNote').exists(),
      );
      final revokeNote = signer.signControl(
        CloudDocumentControlEntry(
          documentId: did,
          author: id,
          seq: 1,
          prevControlHash: noteGrant.recordHash,
          controlId: 'c' * 64,
          membershipEpoch: 1,
          nextEpoch: 2,
          op: CloudDocumentControlOp.revoke,
          target: peer,
          role: null,
          epochKeyCommitment: closed.keyCommitment,
          epochEnvelopeHash: closed.bundleHash,
          closedEpochFrontier: {
            peer.hex: CloudDocumentAuthorHead(
              seq: 0,
              hash: browserRow.recordHash,
            ),
            id.hex: CloudDocumentAuthorHead(
              seq: 3,
              hash: signedExtra.recordHash,
            ),
          },
          createdAtMs: ts + 3,
          authorPubKey: Uint8List(32),
          signature: Uint8List(64),
        ),
      );
      final revokedNote = CloudDocumentFrame(
        kind: CloudDocumentFrameKind.snapshot,
        root: noteRoot,
        controls: [noteGrant, revokeNote],
        // An unavailable payload must not preserve a withdrawn grant.
        // The linked editor and collections below also test full snapshots.
        operations: [...received.operations, signedExtra],
        envelopes: [initial, shared, closed],
        payloads: received.payloads,
      );
      // The native receiver must be able to adopt a browser-created grant
      // and read the subsequent update through the ordinary document store.
      cold = true;
      expect(identityDocumentFor(peer), isNull);
      replication.learnEditorDocument = (from, pk, msg, sig, doc) async {
        if (from == peer &&
            verifyEditorDocument(
              held: firstDocument,
              supplied: doc,
              author: from,
              publicKey: pk,
              message: msg,
              signature: sig,
              lib: library,
            )) {
          firstDocument = doc;
        }
      };
      String? browserOwned;
      var sawEditor = false;
      var sawViewer = false;
      var sawRevoke = false;
      messaging.onCloudDocumentFrame = (from, wire) async {
        final update = CloudDocumentFrame.decode(wire);
        if (from != peer || update == null || update.root.owner != peer) {
          return false;
        }
        final key = update.root.documentId.hex;
        if (browserOwned != null && browserOwned != key) return false;
        if (browserOwned == null) {
          expect(verifyCloudDocumentRoot(update.root, lib: library), isFalse);
          final forged = jsonDecode(wire);
          forged['ownerDocument'] = base64Encode(ownerDoc!);
          if (await replication.ingest(from, jsonEncode(forged)) ||
              firstDocument != null) {
            return false;
          }
        }
        if (!await replication.ingest(from, wire)) return false;
        if (browserOwned == null) {
          if (update.kind != CloudDocumentFrameKind.invite ||
              !await replication.adopt(key)) {
            return false;
          }
          browserOwned = key;
        }
        final doc = await replication.loadRichText(key);
        if (doc?.snapshot.text == 'Browser owner') {
          if (doc?.localRole == CloudDocumentRole.editor) sawEditor = true;
          if (sawEditor && doc?.localRole == CloudDocumentRole.viewer) {
            sawViewer = true;
          }
        }
        if (sawViewer &&
            update.controls.last.op == CloudDocumentControlOp.revoke) {
          final list = await replication.listDocuments();
          sawRevoke = list.any(
            (d) => d.root.documentId.hex == key && d.localRole == null,
          );
        }
        return true;
      };
      await messaging.sendCloudDocumentFrame(
        peer,
        did.hex,
        revokedNote.encode(),
      );
      await until('native adopted browser-owned note', () async => sawEditor);
      await until('native received browser downgrade', () async => sawViewer);
      await until('native received browser withdrawal', () async => sawRevoke);
      expect(firstDocument, isNotNull);
      cold = false;
      replication.learnEditorDocument = groups.learnEditorDocument;
      final reference = await messaging.registerGroupContent(
        Uint8List.fromList(List.generate(12017, (i) => i % 241)),
        name: 'space-reference.bin',
      );
      messaging.onGroupContentRequest = (sender, json) async {
        final allowed = await groups.handleContentRequest(json);
        stdout.writeln('Native group grant: $allowed');
      };
      messaging.onGroupEntry = (sender, json) =>
          groups.receiveGroupFrame(sender, json, fromStranger: false);
      final adminGrants = <String>[];
      final participantPosts = <String>[];
      late GroupService memberGroups;
      late MessagingService memberMessaging;
      late CloudDocumentEnvelopeService memberEnvelopes;
      late HiddenVolumeStorage memberStorage;
      Future<(NodeId, Uint8List, String)> startMember() async {
        final storage = HiddenVolumeStorage.async(
          workerSpaceOpener('${root.path}/member.hv'),
        );
        addTearDown(storage.close);
        expect(
          await storage.open(
            password: 'browser-pair-test',
            createIfMissing: true,
          ),
          isTrue,
        );
        final port = await RawDatagramSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final number = port.port;
        port.close();
        final phrase = veilGeneratePhrase()!;
        final stack = await RealVeilStack.startDeniable(
          storage: storage,
          runtimeDirBase: '${root.path}/member-runtime',
          lib: DynamicLibrary.open(path),
          listenPort: number,
          identityPhrase: phrase,
          useBundledSeeds: false,
          meetingPoints: const [],
          bootstrapPeers: [
            BootstrapPeerCfg(
              transport: 'ws://127.0.0.1:18088/ws',
              publicKey: env['PAIR_PK']!,
              nonce: env['PAIR_NONCE']!,
            ),
          ],
        );
        addTearDown(stack.dispose);
        final transport = stack.transport as VeilFlutterTransport;
        final memberDoc = (await stack.refreshSovereignDocument(storage))!;
        final memberIdentity = (await storage.loadNodeConfig())!;
        await until(
          'second native participant',
          () async => (await transport.peers()).any((p) => p.isActive),
        );
        memberStorage = storage;
        memberEnvelopes = CloudDocumentEnvelopeService(
          transport.mailboxCrypto(),
        );
        final member = stack.myInvite.nodeId;
        memberMessaging = MessagingService(transport, storage, anonymous: false)
          ..ratchet = ratchetPersistenceFor(stack, storage)
          ..selfIdentityHex = () async => member.hex;
        memberGroups = GroupService(
          storage,
          NativeGroupSigner(
            identityToml: memberIdentity,
            selfId: member,
            selfPubKey: EmbeddedNode.signMessage(
              memberIdentity,
              Uint8List.fromList([1]),
              lib: DynamicLibrary.open(path),
            ).publicKey,
            lib: DynamicLibrary.open(path),
          ),
          epochService: GroupEpochService(transport.mailboxCrypto()),
          send: (dst, _, wire) async {
            if (dst == peer && jsonDecode(wire)['p'] != null) {
              participantPosts.add(wire);
            }
            if (dst == peer && jsonDecode(wire)['cke'] != null) {
              adminGrants.add(wire);
            }
          },
        );
        addTearDown(memberGroups.dispose);
        addTearDown(
          registerIdentityDocumentLookup(
            (who) => who == member ? memberDoc : memberGroups.peerDocument(who),
          ),
        );
        memberMessaging.onGroupEntry = (sender, json) =>
            memberGroups.receiveGroupFrame(sender, json, fromStranger: false);
        memberMessaging.start();
        addTearDown(memberMessaging.dispose);
        return (member, memberDoc, memberIdentity);
      }

      final (member, memberDoc, memberIdentity) = await startMember();
      final publicPosts = env['XVEIL_TEST_PUBLIC_POSTS'] == '1';
      late NodeId replyId;
      late NodeId tripleId;
      final extraChannelId = NodeId(Uint8List(32)..fillRange(0, 32, 99));
      late String initialChannel;
      late String invalidChannel;
      late String memberDelta;
      late String directDelta;
      for (final n in [1, 2, 3]) {
        final gid = NodeId(Uint8List(32)..fillRange(0, 32, n));
        final manifest = signSpaceGenesisManifest(
          identityToml: identity,
          lib: DynamicLibrary.open(path),
          unsigned: SpaceManifest.space(
            spaceId: gid,
            owner: id,
            genesisPubKey: genesis,
            name: 'Тест №$n',
            visibility: n == 2 && publicPosts
                ? SpaceVisibility.public
                : SpaceVisibility.private,
            createdAtMs: DateTime.now().millisecondsSinceEpoch,
            description: n != 2 ? 'Короткий' : 'Длинный 🌍' * 220,
          ),
        );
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
          createdBy: id,
          createdAtMs: manifest.createdAtMs,
        );
        final control = signControlEntry(
          identityToml: identity,
          lib: DynamicLibrary.open(path),
          unsigned: ControlEntry(
            version: 2,
            groupId: gid,
            author: id,
            seq: 0,
            prevHash: '',
            op: ControlOp.createChannel,
            target: null,
            role: null,
            policyVersion: 0,
            createdAtMs: manifest.createdAtMs,
            signature: Uint8List(0),
            channel: channel,
          ),
        );
        final controls = [control];
        if (n == 3) {
          final created = manifest.createdAtMs + 1;
          controls.add(
            signControlEntry(
              identityToml: identity,
              lib: DynamicLibrary.open(path),
              unsigned: ControlEntry(
                version: 2,
                groupId: gid,
                author: id,
                seq: 1,
                prevHash: controlEntryHash(control),
                op: ControlOp.createChannel,
                target: null,
                role: null,
                policyVersion: 0,
                createdAtMs: created,
                signature: Uint8List(0),
                channel: SpaceChannel(
                  spaceId: gid,
                  channelId: extraChannelId,
                  kind: SpaceChannelKind.text,
                  name: 'дизайн',
                  description: '',
                  position: 1,
                  isDefault: false,
                  archived: false,
                  history: SpaceChannelHistory.fromJoin,
                  createdBy: id,
                  createdAtMs: created,
                ),
              ),
            ),
          );
        }
        final extra = <String, dynamic>{};
        if (n >= 2) {
          final random = Random.secure();
          final key = Uint8List.fromList(
            List.generate(32, (_) => random.nextInt(256)),
          );
          final sealed = await GroupEpochService(transport.mailboxCrypto())
              .sealEpoch(
                groupId: gid,
                epoch: 1,
                epochKey: key,
                recipients: [id, peer, if (n == 3) member],
              );
          for (final newMember in [peer, if (n == 3) member, null]) {
            final adding = newMember != null;
            controls.add(
              signControlEntry(
                identityToml: identity,
                lib: DynamicLibrary.open(path),
                unsigned: ControlEntry(
                  version: 2,
                  groupId: gid,
                  author: id,
                  seq: controls.length,
                  prevHash: controlEntryHash(controls.last),
                  op: adding ? ControlOp.addMember : ControlOp.rotateEpoch,
                  target: newMember,
                  role: adding
                      ? (publicPosts && (n == 2 || newMember == member)
                            ? GroupRole.admin
                            : GroupRole.member)
                      : null,
                  policyVersion: 0,
                  createdAtMs: manifest.createdAtMs + controls.length,
                  signature: Uint8List(0),
                  epochDescriptor: adding ? null : sealed.descriptor,
                ),
              ),
            );
          }
          final rows = <GroupMessage>[];
          for (final text in [
            'Первое 🔐',
            if (n == 3) 'От участника',
            'Второе',
            if (n == 3) 'Ещё от участника',
            if (n == 3) 'Обновление участника',
            if (n == 3) 'Напрямую от участника',
          ]) {
            final other = text.contains('участника');
            final author = other ? member : id;
            final chain = rows.where((r) => r.author == author).toList();
            final prev = chain.isEmpty ? '' : groupMessageHash(chain.last);
            final ts = manifest.createdAtMs + controls.length + rows.length;
            final encrypted = await encryptGroupPayload(
              groupId: gid,
              membershipEpoch: 1,
              author: author,
              seq: chain.length,
              prevHash: prev,
              policyVersion: 0,
              createdAtMs: ts,
              clearText: GroupMessageCleartext(
                body: text,
                // An INLINE attachment on an EXISTING row, not an extra one: a new
                // row would shift the message counts later stages assert.
                //
                // It must be IMAGE-shaped. The legacy inline shape requires positive
                // width and height (media_object.dart:77-83); a file with no
                // dimensions encodes as v=1 + att with w=0,h=0 and the decoder
                // refuses it, which fails the WHOLE channel read. That is why the
                // first attempt at this stage broke reading.
                attachment: n == 2 && text == 'Второе'
                    ? MediaObject(
                        kind: 'image',
                        name: 'pic.png',
                        mimeType: 'image/png',
                        width: 2,
                        height: 2,
                        inlinePreviewB64: base64Encode([1, 2, 3, 4]),
                      )
                    : n == 2 && text == 'Первое 🔐'
                    ? MediaObject(
                        kind: 'file',
                        name: 'space-reference.bin',
                        mimeType: 'application/octet-stream',
                        size: 12017,
                        contentId: reference,
                      )
                    : null,
              ).encode(),
              epochKey: key,
            );
            rows.add(
              signGroupMessage(
                identityToml: other ? memberIdentity : identity,
                lib: DynamicLibrary.open(path),
                unsigned: GroupMessage(
                  groupId: gid,
                  channelId: channel.channelId,
                  author: author,
                  seq: chain.length,
                  prevHash: prev,
                  body: '',
                  version: 2,
                  membershipEpoch: 1,
                  encryptedPayload: encrypted,
                  policyVersion: 0,
                  createdAtMs: ts,
                  signature: Uint8List(0),
                ),
              ),
            );
          }
          key.fillRange(0, key.length, 0);
          if (n == 3) {
            tripleId = gid;
            directDelta = jsonEncode({
              'mid': gid.hex,
              'mh': GroupService.manifestHash(manifest),
              'c': [],
              'g': [rows.removeLast().toJson()],
            });
            memberDelta = jsonEncode({
              'mid': gid.hex,
              'mh': GroupService.manifestHash(manifest),
              'c': [],
              'g': [rows.removeLast().toJson()],
            });
          }
          extra['g'] = rows.map((r) => r.toJson()).toList();
          extra['ke'] = [sealed.envelopeFor(peer)!.toJson()];
          if (n == 3) {
            extra['docs'] = {member.hex: base64Encode(memberDoc)};
            final triple = jsonEncode({
              'm': manifest.toJson(),
              'c': controls.map((r) => r.toJson()).toList(),
              ...extra,
              'ke': [
                for (final who in [id, peer, member])
                  sealed.envelopeFor(who)!.toJson(),
              ],
            });
            expect(await groups.ingestSnapshot(triple), isTrue);
            expect(await memberGroups.ingestSnapshot(triple), isTrue);
            await File('${target.path}.member').writeAsString(member.hex);
            await messaging.sendGroupSnapshot(
              peer,
              gid.hex,
              jsonEncode({
                'm': manifest.toJson(),
                'c': controls.map((r) => r.toJson()).toList(),
                ...extra,
                'docs': {member.hex: base64Encode(ownerDoc!)},
              }),
            );
            await until(
              'wrong member document rejected',
              () => File('${target.path}.wrongMember').exists(),
            );
          } else {
            replyId = gid;
            expect(
              await groups.ingestSnapshot(
                jsonEncode({
                  'm': manifest.toJson(),
                  'c': controls.map((r) => r.toJson()).toList(),
                  ...extra,
                  'ke': [
                    sealed.envelopeFor(id)!.toJson(),
                    sealed.envelopeFor(peer)!.toJson(),
                  ],
                }),
              ),
              isTrue,
            );
          }
        }
        if (n == 2) {
          final corrupt = jsonDecode(jsonEncode(extra)) as Map;
          corrupt['g'][1]['sig'] = base64Encode(Uint8List(64));
          invalidChannel = jsonEncode({
            'm': manifest.toJson(),
            'c': controls.map((r) => r.toJson()).toList(),
            ...corrupt,
          });
          await messaging.sendGroupSnapshot(peer, gid.hex, invalidChannel);
          await until(
            'invalid channel chain rejected',
            () => File('${target.path}.checked').exists(),
          );
        }
        final channelWire = jsonEncode({
          'm': manifest.toJson(),
          'c': controls.map((r) => r.toJson()).toList(),
          'g': [],
          ...extra,
        });
        if (n == 2) initialChannel = channelWire;
        await messaging.sendGroupSnapshot(peer, gid.hex, channelWire);
      }
      await File('${target.path}.complete').writeAsString('ok');
      await until(
        'browser channel reply',
        () async =>
            (await groups.messagesOf(
                  replyId,
                  channelId: defaultSpaceChannelId(replyId),
                ))
                .where((msg) => msg.author == peer)
                .map((msg) => msg.body)
                .join(',') ==
            'Ответ из Chrome,Ещё один',
      );
      expect(
        await groups.postMessage(
          replyId,
          'Принято',
          channelId: defaultSpaceChannelId(replyId),
          broadcast: false,
        ),
        isTrue,
      );
      final updated = groups.snapshotJson(
        (await groups.load(replyId))!,
        recipient: peer,
      );
      expect(jsonDecode(updated)['g'], hasLength(5));
      expect(jsonDecode(updated)['ke'], isNull);
      await messaging.sendGroupSnapshot(peer, replyId.hex, updated);
      await until(
        'return snapshot read',
        () => File('${target.path}.merged').exists(),
      );
      Future<bool> pendingDelta(
        String wire, [
        NodeId? groupId,
        HiddenVolumeStorage? senderStorage,
        NodeId? recipient,
      ]) async {
        final gid = groupId ?? replyId;
        final hash = crypto.sha256.convert(
          utf8.encode(
            'xveil.replication.group-snapshot.v1\u0000${gid.hex}\u0000$wire',
          ),
        );
        final tid = 'grp:${gid.hex}:$hash:${(recipient ?? peer).hex}';
        final source = senderStorage ?? storage;
        return (await source.pendingOutboxFrames()).any(
          (f) => f.frameId == tid || f.frameId.startsWith('grpc:$tid:'),
        );
      }

      await until(
        'full channel snapshot acknowledged',
        () async => !await pendingDelta(initialChannel),
      );
      expect(await pendingDelta(invalidChannel), isTrue);
      Future<String> sendFeed(int count) async {
        var wire = groups.snapshotJson(
          (await groups.load(replyId))!,
          recipient: peer,
        );
        final data = jsonDecode(wire);
        expect(data['p'], hasLength(count));
        if (count == 2) {
          // A compact update carries only the new signed revision.
          wire = jsonEncode({
            'mid': replyId.hex,
            'mh': crypto.sha256
                .convert(utf8.encode(jsonEncode(data['m'])))
                .toString()
                .substring(0, 32),
            'c': [],
            'g': [],
            'p': [data['p'].last],
          });
        }
        if (count == 1) {
          data['p'][0]['sig'] = base64Encode(Uint8List(64));
          final invalid = jsonEncode(data);
          await messaging.sendGroupSnapshot(peer, replyId.hex, invalid);
          await messaging.sendGroupSnapshot(peer, replyId.hex, wire);
          await until('post ack', () async => !await pendingDelta(wire));
          expect(await pendingDelta(invalid), isTrue);
        } else {
          await messaging.sendGroupSnapshot(peer, replyId.hex, wire);
          await until(
            'revision $count ack',
            () async => !await pendingDelta(wire),
          );
        }
        return wire;
      }

      final publication = await groups.publishSpacePost(
        replyId,
        body: 'Публикация',
        broadcast: false,
      );
      expect(publication, isNotNull);
      expect(
        await groups.reactToSpacePost(
          replyId,
          publication!.postId,
          '👍',
          broadcast: false,
        ),
        isTrue,
      );
      final originalPost = await sendFeed(1);
      expect(
        await groups.editSpacePost(
          replyId,
          publication.postId,
          title: '',
          body: 'Исправлено',
          broadcast: false,
        ),
        isNotNull,
      );
      await sendFeed(2);
      expect(
        await groups.deleteSpacePost(
          replyId,
          publication.postId,
          broadcast: false,
        ),
        isTrue,
      );
      await sendFeed(3);
      await messaging.sendGroupSnapshot(peer, replyId.hex, originalPost);
      await until(
        'stale snapshot ack',
        () async => !await pendingDelta(originalPost),
      );
      for (final body in [
        'Отдельное сообщение',
        'Длинная запись ${'я' * 950}',
      ]) {
        final count = deltas.length;
        expect(
          await groups.postMessage(
            replyId,
            body,
            channelId: defaultSpaceChannelId(replyId),
          ),
          isTrue,
        );
        await until('native channel delta', () async => deltas.length > count);
        final wire = deltas.last;
        final delta = jsonDecode(wire);
        expect(delta['c'], isEmpty);
        expect(delta['g'], hasLength(1));
        final forged = jsonDecode(wire);
        forged['g'].single['sig'] = base64Encode(Uint8List(64));
        await messaging.sendGroupSnapshot(
          peer,
          replyId.hex,
          jsonEncode(forged),
        );
        await messaging.sendGroupSnapshot(peer, replyId.hex, wire);
        await until(
          'channel delta acknowledged',
          () async => !await pendingDelta(wire),
        );
        expect(await pendingDelta(jsonEncode(forged)), isTrue);
      }
      final channelId = defaultSpaceChannelId(replyId);
      final reacted = (await groups.messagesOf(
        replyId,
        channelId: channelId,
      )).singleWhere((m) => m.body == 'Отдельное сообщение');
      final beforeReaction = deltas.length;
      expect(await groups.react(replyId, reacted.ref, '🔥'), isTrue);
      await until(
        'native reaction delta',
        () async => deltas.length > beforeReaction,
      );
      final reactionWire = deltas.last;
      expect(jsonDecode(reactionWire)['r'], hasLength(1));
      await messaging.sendGroupSnapshot(peer, replyId.hex, reactionWire);
      await until(
        'encrypted channel reaction acknowledged',
        () async => !await pendingDelta(reactionWire),
      );
      final deletion = await groups.moderateSpace(
        replyId,
        kind: SpaceModerationKind.deleteMessage,
        target: peer,
        scope: SpaceModerationScope.channel,
        reason: 'native moderation test',
        channelId: channelId,
        reference: SpaceModerationReference(
          kind: SpaceModerationReferenceKind.message,
          author: peer,
          seq: 0,
          channelId: channelId,
        ),
      );
      expect(deletion, isNotNull);
      final moderated = groups.snapshotJson(
        (await groups.load(replyId))!,
        recipient: peer,
      );
      await messaging.sendGroupSnapshot(peer, replyId.hex, moderated);
      await messaging.sendGroupSnapshot(peer, tripleId.hex, memberDelta);
      await until(
        'member channel delta acknowledged',
        () async => !await pendingDelta(memberDelta, tripleId),
      );
      await until('browser publication edits and deletion', () async {
        final rows =
            (await groups.load(
                replyId,
              ))!.posts.where((p) => p.author == peer).toList()
              ..sort((a, b) => a.seq.compareTo(b.seq));
        if (rows.length != 4 ||
            rows.any((p) => p.isEncrypted == publicPosts) ||
            rows[2].targetSeq != 0 ||
            rows[2].operation.name != 'edit' ||
            rows[3].targetSeq != 1 ||
            rows[3].operation.name != 'delete') {
          return false;
        }
        final posts = await groups.postsOf(replyId);
        return posts.length == 1 &&
            posts.single.root.author == peer &&
            posts.single.root.seq == 0 &&
            posts.single.effective.seq == 2 &&
            posts.single.effective.title == 'Новый заголовок' &&
            posts.single.effective.body == 'Новый текст';
      });
      final discussionId = '${peer.hex}:0';
      await until('browser channel and post reactions', () async {
        final bundle = (await groups.load(replyId))!;
        final publicRows =
            bundle.publicReactions.where((r) => r.author == peer).toList()
              ..sort((a, b) => a.seq.compareTo(b.seq));
        if (publicRows.length != (publicPosts ? 3 : 0)) return false;
        if (publicPosts) {
          expect(
            publicRows.map((r) => r.emoji),
            orderedEquals(['👍', '🔥', '']),
          );
        }
        final reactions = bundle.reactions.where((r) => r.author == peer);
        final messages = await groups.reactionsOf(replyId);
        final posts = await groups.spacePostReactionsOf(replyId);
        return reactions.length == (publicPosts ? 6 : 3) &&
            reactions.every((r) => r.isMembershipEncrypted) &&
            messages[reacted.ref]?['👍'] == null &&
            messages[reacted.ref]?['🔥']?.length == 1 &&
            posts[discussionId]?['❤️']?.single == peer;
      });
      if (publicPosts) {
        expect(
          await groups.reactToSpacePost(
            replyId,
            discussionId,
            '👏',
            publiclyVisible: true,
            broadcast: false,
          ),
          isTrue,
        );
        final held = (await groups.load(replyId))!;
        final pr = held.publicReactions.singleWhere((r) => r.author == id);
        final wire = jsonEncode({
          'm': held.manifest.toJson(),
          'c': [],
          'g': [],
          'r': [
            held.reactions
                .singleWhere((r) => r.author == id && r.seq == pr.seq)
                .toJson(),
          ],
          'pr': [pr.toJson()],
        });
        final bad = jsonDecode(wire);
        bad['pr'].single['signature'] = base64Encode(Uint8List(64));
        final forged = jsonEncode(bad);
        await messaging.sendGroupSnapshot(peer, replyId.hex, forged);
        await messaging.sendGroupSnapshot(peer, replyId.hex, wire);
        await until(
          'public reaction acknowledged',
          () async => !await pendingDelta(wire),
        );
        expect(await pendingDelta(forged), isTrue);
      }
      await until('encrypted browser comments', () async {
        final comments = await groups.spacePostCommentsOf(
          replyId,
          discussionId,
        );
        return comments.length == 2 &&
            comments.every((c) => c.author == peer && c.root.isEncrypted) &&
            comments.map((c) => c.body).toSet().containsAll({
              'Первый отзыв',
              'Второй отзыв',
            });
      });
      Future<void> deliverComment({bool checkTampering = false}) async {
        final b = (await groups.load(replyId))!;
        final row = b.messages
            .where((m) => m.author == id && m.spacePostId == discussionId)
            .reduce((a, b) => a.seq > b.seq ? a : b);
        final wire = jsonEncode({
          'm': b.manifest.toJson(),
          'c': [],
          'g': [row.toJson()],
          if (publicPosts)
            'pc': b.publicComments
                .where((c) => c.author == id && c.seq == row.seq)
                .map((c) => c.toJson())
                .toList(),
        });
        String? forged;
        if (publicPosts && checkTampering) {
          final invalid = jsonDecode(wire);
          invalid['pc'].single['signature'] = base64Encode(Uint8List(64));
          forged = jsonEncode(invalid);
          await messaging.sendGroupSnapshot(peer, replyId.hex, forged);
        }
        await messaging.sendGroupSnapshot(peer, replyId.hex, wire);
        await until(
          'native comment ${row.seq} acknowledged',
          () async => !await pendingDelta(wire),
        );
        if (forged != null) expect(await pendingDelta(forged), isTrue);
      }

      expect(
        await groups.commentOnSpacePost(
          replyId,
          discussionId,
          'Ответ владельца',
          publiclyVisible: publicPosts,
          broadcast: false,
        ),
        isTrue,
      );
      await deliverComment(checkTampering: true);
      final ref = (await groups.spacePostCommentsOf(
        replyId,
        discussionId,
      )).singleWhere((c) => c.author == id).ref;
      expect(
        await groups.editSpacePostComment(
          replyId,
          discussionId,
          ref,
          'Исправленный ответ',
          broadcast: false,
        ),
        isTrue,
      );
      await deliverComment();
      expect(
        await groups.deleteSpacePostComment(
          replyId,
          discussionId,
          ref,
          broadcast: false,
        ),
        isTrue,
      );
      await deliverComment();
      await until('browser comment mutations and reply', () async {
        final thread = await groups.spacePostCommentsOf(replyId, discussionId);
        final root = thread
            .where((c) => c.body == 'Исправленный отзыв' && c.edited)
            .firstOrNull;
        return thread.length == 2 &&
            root != null &&
            thread.any(
              (c) => c.body == 'Ответ из браузера' && c.replyTo == root.ref,
            );
      });
      final copies = (await groups.load(replyId))!.publicComments
          .where((c) => c.author == peer && c.postId == discussionId)
          .toList();
      expect(copies.length, publicPosts ? 4 : 0);
      if (publicPosts) {
        expect(
          copies.map((c) => c.operation.name),
          orderedEquals(['create', 'create', 'edit', 'delete']),
        );
        expect(copies.any((c) => c.body == 'Ответ из браузера'), isFalse);
        stdout.writeln(
          'PASS public comment edits and removal, private reply stayed private',
        );
      }
      if (publicPosts) {
        await until('browser administrator channel mutations', () async {
          final b = (await groups.load(replyId))!;
          final rows =
              b.control
                  .where((e) => e.author == peer && e.channel != null)
                  .toList()
                ..sort((a, b) => a.seq.compareTo(b.seq));
          if (rows.length != 5) return false;
          expect(rows.first.op, ControlOp.createChannel);
          final folder = rows.first.channel!;
          expect(folder.kind, SpaceChannelKind.category);
          expect(folder.name, 'Команда');
          expect(rows[1].channel!.categoryId, isNull);
          for (final row in rows.skip(2)) {
            expect(row.channel!.categoryId, folder.channelId);
            expect(row.channel!.channelId, rows[1].channel!.channelId);
          }
          expect(
            rows.skip(1).map((e) => e.channel!.archived),
            orderedEquals([false, false, true, false]),
          );
          expect(rows.last.channel!.name, 'Обсуждения');
          return true;
        });
        final start = deltas.length;
        final hidden = await groups.createChannel(
          replyId,
          name: 'Закрытый раздел',
          kind: SpaceChannelKind.text,
          access: SpaceChannelAccess.restricted,
          members: [peer],
        );
        expect(hidden, isNotNull);
        await until(
          'protected channel invitation',
          () async => deltas.length > start,
        );
        final invitation = deltas.last;
        expect(jsonDecode(invitation)['cke'], hasLength(2));
        await messaging.sendGroupSnapshot(peer, replyId.hex, invitation);
        await until(
          'protected channel key acknowledged',
          () async => !await pendingDelta(invitation),
        );
        final beforePost = deltas.length;
        expect(
          await groups.postMessage(
            replyId,
            'Только участникам',
            channelId: hidden,
            attachment: MediaObject(
              kind: 'file',
              name: 'restricted.bin',
              mimeType: 'application/octet-stream',
              size: 5119,
              contentId: await messaging.registerGroupContent(
                Uint8List.fromList(List.generate(5119, (i) => i % 233)),
                name: 'restricted.bin',
              ),
            ),
          ),
          isTrue,
        );
        await until(
          'protected message',
          () async => deltas.length > beforePost,
        );
        final privateRow = deltas.last;
        expect(jsonDecode(privateRow)['g'].single['v'], 3);
        await messaging.sendGroupSnapshot(peer, replyId.hex, privateRow);
        await until(
          'protected channel message acknowledged',
          () async => !await pendingDelta(privateRow),
        );
        await until(
          'native decrypted protected browser replies',
          () async =>
              (await groups.messagesOf(replyId, channelId: hidden))
                  .where((m) => m.author == peer && m.isChannelEncrypted)
                  .map((m) => m.body)
                  .join(',') ==
              'Закрытый ответ,Ещё один ответ',
        );
        final target = (await groups.messagesOf(
          replyId,
          channelId: hidden,
        )).singleWhere((m) => m.body == 'Только участникам');
        await until('protected reaction from browser', () async {
          final visible = await groups.reactionsOf(replyId);
          return visible[target.ref]?['👍']?.single == peer;
        });
        final beforePrivateReaction = deltas.length;
        expect(await groups.react(replyId, target.ref, '🔥'), isTrue);
        await until(
          'protected reaction delta',
          () async => deltas.length > beforePrivateReaction,
        );
        final wireReaction = deltas.last;
        expect(jsonDecode(wireReaction)['r'].single['v'], 7);
        await messaging.sendGroupSnapshot(peer, replyId.hex, wireReaction);
        await until('protected reaction removal from browser', () async {
          final visible = (await groups.reactionsOf(replyId))[target.ref];
          return visible?['🔥']?.length == 1 && visible?['👍'] == null;
        });
      }
      await until(
        'member invitation',
        () async =>
            (await memberStorage.getContact(peer))?.status ==
            ContactStatus.pendingIncoming,
      );
      await memberMessaging.acceptContact(peer);
      for (final receiver in [groups, memberGroups]) {
        await until(
          'group reply delivered to ${receiver == groups ? "owner" : "member"}',
          () async {
            Future<String> inChannel(NodeId cid) async =>
                (await receiver.messagesOf(
                  tripleId,
                  channelId: cid,
                )).where((m) => m.author == peer).map((m) => m.body).join(',');
            return await inChannel(defaultSpaceChannelId(tripleId)) ==
                    'Ответ всей группе' &&
                await inChannel(extraChannelId) == 'Эскиз,Макет';
          },
        );
        final sketch = (await receiver.messagesOf(
          tripleId,
          channelId: extraChannelId,
        )).singleWhere((m) => m.author == peer && m.body == 'Эскиз');
        expect(sketch.attachment?.width, 96);
        expect(sketch.attachment?.height, 96);
        expect(sketch.attachment?.dataB64, startsWith('/9j/'));
      }
      final corruptDirect = jsonDecode(directDelta);
      corruptDirect['g'].single['sig'] = base64Encode(Uint8List(64));
      final badDirect = jsonEncode(corruptDirect);
      await memberMessaging.sendGroupSnapshot(peer, tripleId.hex, badDirect);
      await memberMessaging.sendGroupSnapshot(peer, tripleId.hex, directDelta);
      await until(
        'direct member update acknowledged',
        () async => !await pendingDelta(directDelta, tripleId, memberStorage),
      );
      expect(await pendingDelta(badDirect, tripleId, memberStorage), isTrue);
      if (publicPosts) {
        final hidden = await memberGroups.createChannel(
          tripleId,
          name: 'Канал администратора',
          kind: SpaceChannelKind.text,
          access: SpaceChannelAccess.restricted,
          members: [peer],
        );
        expect(hidden, isNotNull);
        await until('admin invitation', () async => adminGrants.isNotEmpty);
        final grant = adminGrants.last;
        // The signed control is valid even when the recipient proof is
        // corrupt. Persisting the control alone must not acknowledge the key.
        final damaged = jsonDecode(grant);
        damaged['cke'].first['sealed'] = base64Encode(Uint8List(32));
        final invalidGrant = jsonEncode(damaged);
        await memberMessaging.sendGroupSnapshot(
          peer,
          tripleId.hex,
          invalidGrant,
        );
        await memberMessaging.sendGroupSnapshot(peer, tripleId.hex, grant);
        await until(
          'admin grant acknowledged',
          () async => !await pendingDelta(grant, tripleId, memberStorage),
        );
        expect(
          await pendingDelta(invalidGrant, tripleId, memberStorage),
          isTrue,
        );
        await until(
          'admin received restricted reply',
          () async => (await memberGroups.messagesOf(
            tripleId,
            channelId: hidden,
          )).any((m) => m.author == peer && m.body == 'Ответ администратору'),
        );
      }
      final otherPost = await memberGroups.publishSpacePost(
        tripleId,
        body: 'Запись участника',
      );
      expect(otherPost?.seq, 0);
      await until(
        'member publication sent',
        () async => participantPosts.isNotEmpty,
      );
      final postWire = participantPosts.single;
      final bad = jsonDecode(postWire);
      expect(bad['c'].single['op'], 'checkpoint');
      bad['c'].single['sig'] = base64Encode(Uint8List(64));
      final invalidPost = jsonEncode(bad);
      await memberMessaging.sendGroupSnapshot(peer, tripleId.hex, invalidPost);
      await memberMessaging.sendGroupSnapshot(peer, tripleId.hex, postWire);
      await until(
        'member publication acknowledged',
        () async => !await pendingDelta(postWire, tripleId, memberStorage),
      );
      expect(await pendingDelta(invalidPost, tripleId, memberStorage), isTrue);
      final beforePosts = deltas.length;
      final ownerPost = await groups.publishSpacePost(
        tripleId,
        body: 'Запись владельца',
      );
      expect(ownerPost?.seq, 0);
      await until(
        'owner publication sent',
        () async => deltas.length > beforePosts,
      );
      final ownerWire = deltas.last;
      await messaging.sendGroupSnapshot(peer, tripleId.hex, ownerWire);
      await until(
        'owner publication acknowledged',
        () async => !await pendingDelta(ownerWire, tripleId),
      );
      expect(
        await memberGroups.deleteSpacePost(tripleId, otherPost!.postId),
        isTrue,
      );
      await until(
        'member deletion sent',
        () async => participantPosts.length == 2,
      );
      final deleteWire = participantPosts.last;
      await memberMessaging.sendGroupSnapshot(peer, tripleId.hex, deleteWire);
      await until(
        'member deletion acknowledged',
        () async => !await pendingDelta(deleteWire, tripleId, memberStorage),
      );
      final request = File('${target.path}.request');
      await until('device link request', () async => request.exists());
      // The owner has not received the participant's checkpoint. A viewer
      // that has both must still enforce the owner's shorter removal log.
      expect(
        await groups.addControlOp(
          tripleId,
          ControlOp.removeMember,
          target: peer,
        ),
        isTrue,
      );
      final withdrawal = groups.snapshotJson(
        (await groups.load(tripleId))!,
        recipient: peer,
      );
      expect(
        (jsonDecode(withdrawal)['c'] as List).every(
          (e) => e['author'] == id.hex,
        ),
        isTrue,
      );
      await messaging.sendGroupSnapshot(peer, tripleId.hex, withdrawal);
      final device = DeviceLinkInvite.parse(await request.readAsString());
      expect(device.namesTheDevice, isTrue);
      expect(device.device.publicKey.length, 32);
      final result = await RealVeilStack.delegateDeviceIntoDocument(
        storage,
        secret: phrase,
        devicePubkey: device.device.publicKey,
        stagingBase: root.path,
      );
      expect(result.documentNamesDevice, isTrue);
      final signed = await stack.refreshSovereignDocument(storage);
      expect(signed, isNotNull);
      ownerDoc = signed;
      final sovereign = await groups.openLocalSovereign(phrase);
      try {
        expect(
          await groups.linkDevice(
            device.nodeId,
            sovereign: sovereign,
            broadcastSnapshot: false,
          ),
          isTrue,
        );
      } finally {
        sovereign.close();
      }
      final token = (await groups.createDeviceLinkToken(
        stack.myInvite,
        sourceDevice: NodeId(blake3Hash(genesis)),
        document: signed,
      ))!;
      final grant = File('${target.path}.grant');
      final staged = File('${grant.path}.tmp');
      await staged.writeAsString(token.toUri());
      await staged.rename(grant.path);
      // An independent owner grants the linked identity an empty note.
      // Verify its device signature and plaintext through native replication.
      await until(
        'linked editor request',
        () async =>
            (await memberStorage.getContact(id))?.status ==
            ContactStatus.pendingIncoming,
      );
      final linkedStore = CloudDocumentStore(memberStorage);
      final linkedNotes = CloudDocumentReplicationService(
        localNodeId: member,
        ourCertVersion: 1,
        store: linkedStore,
        envelopes: memberEnvelopes,
        signer: NativeCloudDocumentSigner(
          identityToml: memberIdentity,
          selfId: member,
          lib: library,
        ),
        sendFrame: memberMessaging.sendCloudDocumentFrame,
        verifyRoot: (r) => verifyCloudDocumentRoot(r, lib: library),
        verifyControl: (c) => verifyCloudDocumentControl(c, lib: library),
        verifyOperation: (o) => verifyCloudDocumentOperation(o, lib: library),
      )..learnEditorDocument = memberGroups.learnEditorDocument;
      addTearDown(linkedNotes.close);
      memberMessaging.onCloudDocumentFrame = (from, wire) async {
        final update = CloudDocumentFrame.decode(wire);
        if (from != id ||
            update == null ||
            update.operations.isEmpty ||
            NodeId(blake3Hash(update.operations.last.authorPubKey)) !=
                device.nodeId) {
          return false;
        }
        return linkedNotes.ingest(from, wire);
      };
      await memberMessaging.acceptContact(id);
      final linkedId = (await linkedNotes.createDocument())!.documentId;
      expect(
        await linkedNotes.grant(linkedId, id, CloudDocumentRole.editor),
        isNotNull,
      );
      await until(
        'linked device signed note edit',
        () async =>
            (await linkedNotes.loadRichText(linkedId))?.snapshot.text ==
            'Связанное устройство',
      );
      await until(
        'linked editor reopened',
        () => File('${target.path}.linkedEdited').exists(),
      );
      // Simulate a competing edit signed by the original device before it
      // observed the browser's append. Never commit the fork on the owner.
      final branch = (await linkedStore.load(linkedId, requireCurrent: true))!;
      try {
        final browserEdit = branch.operations.singleWhere(
          (o) => o.author == id,
        );
        final competing = CloudDocumentOperation(
          documentId: browserEdit.documentId,
          membershipEpoch: browserEdit.membershipEpoch,
          author: id,
          seq: browserEdit.seq,
          prevAuthorHash: browserEdit.prevAuthorHash,
          operationId: '4' * 64,
          parentOperationIds: browserEdit.parentOperationIds,
          opType: browserEdit.opType,
          payloadHash: '0' * 64,
          createdAtMs: DateTime.now().millisecondsSinceEpoch,
          authorPubKey: Uint8List(32),
          signature: Uint8List(64),
        );
        final competingPayload = await encryptCloudDocumentPayload(
          operation: competing,
          clearText: CloudRichTextEdit.insert(
            afterAtomId: null,
            text: 'Другой вариант',
          ).encode(),
          epochKey: branch.localEpochKeys[competing.membershipEpoch]!,
        );
        final fork = CloudDocumentFrame(
          kind: CloudDocumentFrameKind.snapshot,
          root: branch.root,
          controls: branch.controls,
          operations: [
            ...branch.operations.where((o) => o.author != id),
            signer.signOperation(
              competing.withPayloadHash(competingPayload.payloadHash),
            ),
          ],
          envelopes: branch.envelopes,
          payloads: [
            ...branch.payloads.where(
              (p) => p.operationId != browserEdit.operationId,
            ),
            competingPayload,
          ],
        );
        await memberMessaging.sendCloudDocumentFrame(
          id,
          linkedId,
          fork.encode(),
        );
      } finally {
        branch.wipeLocalEpochKeys();
      }
      await until(
        'linked editor preserved competing edits',
        () => File('${target.path}.linkedFork').exists(),
      );
      expect(await linkedNotes.revoke(linkedId, id), isNotNull);
      await until(
        'browser ready for shared collections',
        () => File('${target.path}.collections').exists(),
      );
      final tasks = (await linkedNotes.createDocument(
        kind: CloudDocumentKind.taskList,
        codec: cloudTaskListCodecV1,
      ))!.documentId;
      final task = CloudTask(
        id: linkedNotes.newCollectionEntityId(),
        title: 'Отчёт',
        notes: 'Версия 1',
        completed: false,
        position: 0,
      );
      expect(
        await linkedNotes.appendCollectionEdits(tasks, [
          CloudCollectionEdit.create(task.id, task.toFields()),
        ]),
        isNotNull,
      );
      expect(
        await linkedNotes.grant(tasks, id, CloudDocumentRole.editor),
        isNotNull,
      );
      await until('linked browser completed native task', () async {
        final rows = (await linkedNotes.loadCollection(tasks))?.snapshot.rows;
        return rows?.length == 1 &&
            rows!.single.id == task.id &&
            rows.single.fields['completed'] == true &&
            rows.single.fields['notes'] == task.notes;
      });
      final calendar = (await linkedNotes.createDocument(
        kind: CloudDocumentKind.calendar,
        codec: cloudCalendarCodecV1,
      ))!.documentId;
      expect(
        (await linkedNotes.grant(
          calendar,
          id,
          CloudDocumentRole.editor,
        ))!.failedRecipients,
        isEmpty,
      );
      await until('linked browser created calendar event', () async {
        final rows = (await linkedNotes.loadCollection(
          calendar,
        ))?.snapshot.rows;
        return rows?.length == 1 &&
            rows!.single.fields['location'] == 'Москва' &&
            rows.single.fields['start'] == 1800000000000;
      });
      await until(
        'linked browser removed event',
        () async =>
            (await linkedNotes.loadCollection(
              calendar,
            ))?.snapshot.rows.isEmpty ==
            true,
      );
      expect(await linkedNotes.revoke(tasks, id), isNotNull);
      expect(await linkedNotes.revoke(calendar, id), isNotNull);
      final sync = File('${target.path}.sync');
      await until(
        'sync recipient',
        () async => await sync.exists() && await sync.length() == 64,
      );
      linkedDevice = device.nodeId;
      messaging.isOwnDevice = groups.isMyDeviceOrMaster;
      messaging.allowStrangerGroupSync = groups.allowStrangerGroupSync;
      String? lostCopy;
      messaging.onGroupEntryFromStranger = (sender, json) async {
        if (json.contains('history from browser')) {
          if (lostCopy == null) {
            // Refuse the first copy before storage or receipt. Chrome must
            // restore the exact signed delta after restarting its session.
            lostCopy = json;
            await File('${target.path}.dropped').writeAsString('ok');
            return false;
          }
          if (lostCopy != json) return false;
        }
        return groups.receiveGroupFrame(sender, json, fromStranger: true);
      };
      final returned = groups.deviceIncoming
          .map((row) => DeviceSyncEvent.fromBody(row.body))
          .firstWhere((e) => e?.payload['body'] == 'history from browser');
      expect(
        await groups.postDeviceEvent(
          DeviceSyncEvent(
            kind: DeviceSyncKind.msgMirror,
            key: 'test-mirror',
            tsMs: DateTime.now().millisecondsSinceEpoch,
            payload: {
              'peer': await sync.readAsString(),
              'dir': 'outgoing',
              'body': 'history from Mac',
            },
          ),
        ),
        isTrue,
      );
      // Retain multi-piece sizes while supplying a decodable preview after rename.
      final pixel = base64Decode(
        'R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==',
      );
      Uint8List picture(int size, int modulus) =>
          Uint8List.fromList(List.generate(size, (i) => i % modulus))
            ..setAll(0, pixel);
      final cloudId = await messaging.registerGroupContent(
        picture(8197, 137),
        name: 'personal.bin',
      );
      final nativeText = utf8.encode('Заметка с устройства');
      final nativeNoteId = await messaging.registerGroupContent(
        Uint8List.fromList(nativeText),
        name: 'Текст',
      );
      final created = DateTime.now().millisecondsSinceEpoch;
      for (final event in [
        DeviceSyncEvent(
          kind: DeviceSyncKind.cloudEntry,
          key: 'native-note',
          tsMs: created,
          payload: {
            'type': 'note',
            'name': 'Текст',
            'mime': 'text/plain; charset=utf-8',
            'cid': nativeNoteId,
            'size': nativeText.length,
            'created': created,
            'rev': 1,
          },
        ),
        DeviceSyncEvent(
          kind: DeviceSyncKind.cloudFolder,
          key: 'root-folder',
          tsMs: created,
          payload: {'name': 'Документы', 'created': created, 'rev': 1},
        ),
        DeviceSyncEvent(
          kind: DeviceSyncKind.cloudEntry,
          key: 'personal',
          tsMs: created,
          payload: {
            'type': 'file',
            'name': 'personal.bin',
            'mime': 'application/octet-stream',
            'thumb': cloudId,
            'size': 8197,
            'cid': cloudId,
            'created': created,
            'rev': 1,
            'folder': 'root-folder',
          },
        ),
        DeviceSyncEvent(
          kind: DeviceSyncKind.cloudEntry,
          key: 'gone',
          tsMs: created,
          payload: {'del': true, 'rev': 2},
        ),
        DeviceSyncEvent(
          kind: DeviceSyncKind.cloudEntry,
          key: 'gone',
          tsMs: created + 1,
          payload: {
            'type': 'file',
            'name': 'stale.bin',
            'size': 8197,
            'cid': cloudId,
            'created': created,
            'rev': 1,
          },
        ),
      ]) {
        expect(
          await groups.postDeviceEvent(
            event,
            attachment: event.payload['cid'] == null
                ? null
                : MediaObject(
                    kind: 'cloud',
                    dataB64: 'AA==',
                    w: 1,
                    h: 1,
                    cid: event.payload['cid'] as String,
                  ),
          ),
          isTrue,
        );
      }
      final siblingFile = await messaging.registerGroupContent(
        Uint8List.fromList(List.generate(12719, (i) => i % 223)),
        name: 'linked-device.bin',
      );
      expect(
        await groups.postDeviceEvent(
          DeviceSyncEvent(
            kind: DeviceSyncKind.msgMirror,
            key: 'test-mirror-file',
            tsMs: DateTime.now().millisecondsSinceEpoch,
            payload: {
              'peer': await sync.readAsString(),
              'dir': 'incoming',
              'body': '',
              'fname': 'linked-device.bin',
              'fsize': 12719,
              'cid': siblingFile,
            },
          ),
          attachment: MediaObject(
            kind: 'file',
            dataB64: 'AA==',
            w: 1,
            h: 1,
            cid: siblingFile,
          ),
        ),
        isTrue,
      );
      await groups.broadcastDeviceGroup();
      final mirror = (await returned.timeout(const Duration(seconds: 30)))!;
      expect(mirror.payload['peer'], await sync.readAsString());
      expect(mirror.payload['st'], 'delivered');
      expect(mirror.payload['dir'], 'outgoing');
      expect(lostCopy, isNotNull);
      stdout.writeln('PASS browser to native mirror after dropped delivery');
      final returnedFile = await groups.deviceIncoming
          .map((row) => DeviceSyncEvent.fromBody(row.body))
          .firstWhere((e) => e?.payload['fname'] == 'from-linked.bin')
          .timeout(const Duration(seconds: 65));
      expect(returnedFile!.payload['st'], 'delivered');
      expect(returnedFile.payload['peer'], await sync.readAsString());
      final returnedCid = returnedFile.payload['cid'] as String;
      expect(
        await groups.fetchGroupContent(
          NodeId.fromHex((await groups.deviceGroupIdHex())!),
          returnedCid,
          device.nodeId,
        ),
        isTrue,
      );
      await until('linked file', () => storage.hasFile(returnedCid));
      expect(
        await storage.loadFile(returnedCid),
        orderedEquals(List.generate(13401, (i) => i % 227)),
      );
      stdout.writeln('PASS linked browser to native file');
      // Isolate supported signed history from any native-only sidecars.
      final deviceGid = NodeId.fromHex((await groups.deviceGroupIdHex())!);
      final held = (await groups.load(deviceGid))!;
      final historyWire = jsonEncode({
        'm': held.manifest.toJson(),
        'c': [for (final c in held.control) c.toJson()],
        'g': [
          for (final row in held.messages)
            if (row.body.contains('test-mirror') ||
                const {
                  'personal',
                  'root-folder',
                }.contains(DeviceSyncEvent.fromBody(row.body)?.key))
              row.toJson(),
        ],
      });
      expect(jsonDecode(historyWire)['g'], hasLength(4));
      await messaging.sendGroupSnapshot(
        device.nodeId,
        deviceGid.hex,
        historyWire,
        requireEnqueue: true,
        awaitInitialSend: false,
      );
      await until(
        'linked browser committed snapshot',
        () async =>
            !await pendingDelta(historyWire, deviceGid, storage, device.nodeId),
      );
      final newFolder = groups.deviceIncoming
          .map((row) => DeviceSyncEvent.fromBody(row.body))
          .firstWhere(
            (e) =>
                e?.kind == DeviceSyncKind.cloudFolder &&
                e?.payload['name'] == 'Из браузера',
          );
      final uploaded = groups.deviceIncoming
          .map((row) => DeviceSyncEvent.fromBody(row.body))
          .firstWhere(
            (e) =>
                e?.kind == DeviceSyncKind.cloudEntry &&
                e?.payload['name'] == 'browser-cloud.bin',
          );
      final metadata = groups.deviceIncoming
          .where((row) {
            final e = DeviceSyncEvent.fromBody(row.body);
            return e?.kind == DeviceSyncKind.cloudEntry &&
                (e?.key == 'personal' || e?.payload['name'] == 'renamed.gif');
          })
          .take(3)
          .toList();
      await File('${target.path}.returnedFile').writeAsString('ok');
      final entry = (await uploaded.timeout(const Duration(seconds: 45)))!;
      final folder = (await newFolder.timeout(const Duration(seconds: 15)))!;
      expect(folder.payload['parent'], 'root-folder');
      expect(entry.payload['folder'], folder.key);
      expect(entry.payload['size'], 17313);
      final updates = await metadata.timeout(const Duration(seconds: 45));
      final names = <String>{};
      for (final row in updates) {
        expect(row.attachment, isNull);
        final e = DeviceSyncEvent.fromBody(row.body)!;
        final name = e.payload['name'] as String;
        names.add(name);
        expect(e.payload['rev'], 1);
        if (e.key == 'personal') {
          expect(e.payload['folder'], isNull);
          expect(e.payload['mime'], 'application/octet-stream');
          expect(e.payload['thumb'], cloudId);
          expect(e.payload['cid'], cloudId);
        } else {
          expect(e.key, entry.key);
          expect(e.payload['folder'], folder.key);
          expect(e.payload['cid'], entry.payload['cid']);
        }
      }
      expect(names, {'personal.bin', 'remote.gif', 'renamed.gif'});
      stdout.writeln('PASS native received metadata without new file versions');
      final uploadId = entry.payload['cid'] as String;
      await until(
        'linked cloud reopened',
        () => File('${target.path}.cloudReady').exists(),
      );
      expect(
        await groups.fetchGroupContent(deviceGid, uploadId, device.nodeId),
        isTrue,
      );
      await until('cloud upload fetched', () => storage.hasFile(uploadId));
      expect(
        await storage.loadFile(uploadId),
        orderedEquals(picture(17313, 219)),
      );
      final replacement = groups.deviceIncoming
          .map((row) => DeviceSyncEvent.fromBody(row.body))
          .firstWhere(
            (e) =>
                e?.kind == DeviceSyncKind.cloudEntry &&
                e?.key == entry.key &&
                e?.payload['rev'] == 2,
          );
      final edits = groups.deviceIncoming
          .map((row) => DeviceSyncEvent.fromBody(row.body))
          .where(
            (e) =>
                e?.kind == DeviceSyncKind.cloudFolder &&
                e?.key == folder.key &&
                e?.payload['rev'] != 1,
          )
          .take(3)
          .toList();
      final browserNotes = groups.deviceIncoming
          .map((row) => DeviceSyncEvent.fromBody(row.body))
          .where(
            (e) =>
                e?.kind == DeviceSyncKind.cloudEntry &&
                e?.payload['type'] == 'note',
          )
          .take(2)
          .toList();
      final recycleEvents = groups.deviceIncoming
          .map((row) => DeviceSyncEvent.fromBody(row.body))
          .where(
            (e) =>
                e?.kind == DeviceSyncKind.cloudEntry &&
                (e?.payload['del'] == true ||
                    (e?.key == 'personal' && e?.payload['rev'] == 3)),
          )
          .take(3)
          .toList();
      await File('${target.path}.cloudStored').writeAsString('ok');
      final revised = (await replacement.timeout(const Duration(seconds: 30)))!;
      expect(revised.payload['folder'], folder.key);
      expect(revised.payload['created'], entry.payload['created']);
      expect(revised.payload['size'], 129);
      expect(revised.payload['cid'], isNot(uploadId));
      stdout.writeln('PASS browser cloud replacement');
      final revisions = await edits.timeout(const Duration(seconds: 45));
      final byRevision = {
        for (final e in revisions) e!.payload['rev']: e.payload,
      };
      expect(byRevision[2]?['name'], 'Архив');
      expect(byRevision[2]?['parent'], 'root-folder');
      expect(byRevision[3]?['name'], 'Архив');
      expect(byRevision[3]?['created'], folder.payload['created']);
      expect(byRevision[3]?['parent'], isNull);
      expect(byRevision[4], {'del': true, 'rev': 4});
      stdout.writeln('PASS native received signed folder changes');

      final bin = await recycleEvents.timeout(const Duration(seconds: 60));
      final deleted = {
        for (final e in bin)
          if (e!.payload['del'] == true) e.key: e.payload['rev'],
      };
      expect(deleted, {entry.key: 3, 'personal': 2});
      final undo = bin.singleWhere(
        (e) => e!.payload['rev'] == 3 && e.key == 'personal',
      )!;
      expect(undo.payload['cid'], cloudId);
      expect(undo.payload['name'], 'remote.gif');
      expect(undo.payload['mime'], 'application/octet-stream');
      expect(undo.payload['thumb'], cloudId);
      stdout.writeln('PASS signed cloud deletions and higher revision restore');
      final notes = await browserNotes.timeout(const Duration(seconds: 60));
      final initialNote = notes.first!;
      final latest = notes.last!;
      expect(latest.key, initialNote.key);
      expect(initialNote.payload['rev'], 1);
      expect(latest.payload['rev'], 2);
      expect(latest.payload['parents'], [initialNote.payload['cid']]);
      expect(latest.payload['mime'], 'text/plain; charset=utf-8');
      final noteCid = latest.payload['cid'] as String;
      expect(
        await groups.fetchGroupContent(deviceGid, noteCid, device.nodeId),
        isTrue,
      );
      await until('cloud note fetched', () => storage.hasFile(noteCid));
      expect(
        await storage.loadFile(noteCid),
        orderedEquals(utf8.encode('Новая строка 🌍')),
      );
      await File('${target.path}.noteStored').writeAsString('ok');
      stdout.writeln('PASS native fetched signed browser note revision');

      await until(
        'browser certificate published',
        () async => File('${target.path}.revoke').exists(),
      );
      final revoked = await RealVeilStack.revokeDeviceFromDocument(
        storage,
        secret: phrase,
        deviceId: device.nodeId.bytes,
        stagingBase: root.path,
      );
      expect(revoked, DocumentRevocation.tombstoned);
      expect(await stack.refreshSovereignDocument(storage), isNotNull);
      expect(await done.timeout(const Duration(seconds: 90)), 0);
    },
    skip: env['XVEIL_WEB_PAIR'] != '1',
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
