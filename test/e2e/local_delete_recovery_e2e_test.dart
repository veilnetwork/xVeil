@Timeout(Duration(minutes: 8))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/device_sync.dart';
import 'package:xveil/state/group_service.dart';

import 'device_fixture.dart';
import 'e2e_env.dart';

void main() {
  final gate = E2eGate.read();
  test('a direct clear keeps the receipt boundary across restart', () async {
    const decade = Duration(days: 3650);
    var offset = Duration.zero;
    final fleet = await E2eFleet.start(
      gate: gate,
      labels: const ['A', 'B'],
      wallClocks: {
        'A': () => DateTime.now().add(offset),
        'B': () => DateTime.now().subtract(offset),
      },
    );
    addTearDown(fleet.dispose);
    final a = fleet.a, b = fleet.b;
    await fleet.introduce(a, b);
    final peer = a.identityNodeId.hex;
    offset = decade;
    expect(await a.messaging.sendText(b.identityNodeId, 'before'), isTrue);
    await waitUntil(
      () async =>
          (await b.storage.loadMessages(peer)).any((m) => m.body == 'before'),
      what: 'the contact receives the original message',
    );
    final original = (await b.storage.loadMessages(
      peer,
    )).singleWhere((m) => m.body == 'before');
    await a.messaging.clearConversation(b.identityNodeId);
    await waitUntil(
      () async => (await b.messaging.pendingClearRequests()).isNotEmpty,
      what: 'the default policy prompts for confirmation',
    );
    final request = (await b.messaging.pendingClearRequests()).single;
    expect(request.beforeLogId, isNotNull);
    expect(await a.messaging.sendText(b.identityNodeId, 'later'), isTrue);
    await waitUntil(
      () async =>
          (await b.storage.loadMessages(peer)).any((m) => m.body == 'later'),
      what: 'new mail arrives before the decision',
    );
    await a.stop();
    offset = -decade;
    await b.restart();
    final held = (await b.messaging.pendingClearRequests()).single;
    expect(held.beforeLogId, request.beforeLogId);
    expect(await b.messaging.answerClearRequest(held, accept: true), isTrue);
    expect(await b.storage.isMessageDeleted(peer, original.id), isTrue);
    expect(
      (await b.storage.loadMessages(peer)).map((row) => row.body),
      contains('later'),
    );
    expect(await b.messaging.pendingClearRequests(), isEmpty);
    E2eLog.line('DIRECT_CLEAR_RECEIPT_CLOCK_PASS');
  }, skip: gate.skip);

  test(
    'a cold sibling replays sealed message edits and deletions at a skewed clock',
    () async {
      const decade = Duration(days: 3650);
      var sourceOffset = Duration.zero, siblingOffset = Duration.zero;
      final fleet = await E2eFleet.start(
        gate: gate,
        labels: const ['A', 'B', 'C'],
        wallClocks: {
          'A': () => DateTime.now().add(sourceOffset),
          'B': () => DateTime.now().add(siblingOffset),
        },
      );
      addTearDown(fleet.dispose);
      final a = fleet.a, b = fleet.b, c = fleet.c;
      await fleet.linkDevice(master: a, target: b);
      await fleet.introduce(a, c);
      final peer = c.identityNodeId;
      final siblingIdentity = b.identityNodeId;
      final siblingDevice = b.deviceNodeId;
      final sourceDevice = a.deviceNodeId;

      Future<String> send(String body) async {
        expect(await a.messaging.sendText(peer, body), isTrue);
        final original = (await a.storage.loadMessages(
          peer.hex,
        )).singleWhere((message) => message.body == body);
        await waitUntil(
          () async =>
              await b.storage.loadMessageById(peer.hex, original.id) != null,
          what: 'the sibling has the original $body',
        );
        return original.id;
      }

      final futureEdit = await send('cold-original-future');
      final pastEdit = await send('cold-original-past');
      final deleted = await send('cold-original-deleted');
      final untouched = await send('cold-original-untouched');
      await b.stop();

      sourceOffset = decade;
      await a.messaging.editOwnMessage(futureEdit, 'cold-edited-future');
      await a.messaging.deleteMessageLocally(deleted);
      sourceOffset = -decade;
      await a.messaging.editOwnMessage(pastEdit, 'cold-edited-past');
      sourceOffset = Duration.zero;
      final sourceGroups = a.groups!;
      final gid = NodeId.fromHex((await sourceGroups.deviceGroupIdHex())!);
      expect(await sourceGroups.compactStateLogs(gid), isNotNull);
      final snapshot = sourceGroups.snapshotJson(
        (await sourceGroups.load(gid))!,
        ownDevice: true,
        recipient: siblingDevice,
      );
      final saved = HiddenVolumeStorage.async(
        workerSpaceOpener('${b.dir.path}/store.hv'),
      );
      expect(await saved.open(password: b.password), isTrue);
      try {
        final toml = (await saved.loadNodeConfig())!;
        final identity = EmbeddedNode.signMessage(toml, Uint8List(0));
        final groups = GroupService(
          saved,
          NativeGroupSigner(
            identityToml: toml,
            selfId: siblingIdentity,
            selfPubKey: identity.publicKey,
          ),
        )..myDevice = siblingDevice;
        try {
          // Persist the authenticated snapshot with no running app bridge.
          expect(
            await groups.ingestSnapshot(
              snapshot,
              fromOwnDevice: true,
              sender: sourceDevice,
            ),
            isTrue,
          );
          expect(
            (await saved.loadMessageById(peer.hex, futureEdit))?.body,
            'cold-original-future',
          );
          expect(await saved.isMessageDeleted(peer.hex, deleted), isFalse);
        } finally {
          await groups.dispose();
        }
      } finally {
        await saved.close();
      }
      // Neither producer is available to deliver the events again.
      await a.stop();
      await c.stop();
      siblingOffset = -decade;
      await b.start();
      await waitUntil(
        () async =>
            (await b.storage.loadMessageById(peer.hex, futureEdit))?.body ==
                'cold-edited-future' &&
            (await b.storage.loadMessageById(peer.hex, pastEdit))?.body ==
                'cold-edited-past' &&
            await b.storage.isMessageDeleted(peer.hex, deleted),
        what: 'cold replay restores both edits and the tombstone from disk',
      );
      expect(await b.storage.loadMessageById(peer.hex, deleted), isNull);
      expect(
        (await b.storage.loadMessageById(peer.hex, untouched))?.body,
        'cold-original-untouched',
      );
      E2eLog.line('COLD_MESSAGE_MUTATIONS_CLOCK_PASS');
    },
    skip: gate.skip,
  );

  test('a linked clear survives restart and ignores opposite clocks', () async {
    const decade = Duration(days: 3650);
    var sourceOffset = Duration.zero, siblingOffset = Duration.zero;
    final fleet = await E2eFleet.start(
      gate: gate,
      labels: const ['A', 'B', 'C'],
      wallClocks: {
        'A': () => DateTime.now().add(sourceOffset),
        'B': () => DateTime.now().add(siblingOffset),
      },
    );
    addTearDown(fleet.dispose);
    final a = fleet.a, b = fleet.b, c = fleet.c;
    await fleet.linkDevice(master: a, target: b);
    await fleet.introduce(a, c);
    final peer = c.identityNodeId;
    final otherConversation = NodeId(Uint8List(32));
    final siblingIdentity = b.identityNodeId;
    final siblingDevice = b.deviceNodeId;
    final sourceDevice = a.deviceNodeId;
    final now = DateTime.now();
    Message message(String id, NodeId conversation, DateTime date, int seq) =>
        Message(
          id: id,
          conversationId: conversation.hex,
          direction: MessageDirection.incoming,
          body: 'clear fixture $id',
          timestamp: date,
          status: MessageStatus.delivered,
          author: conversation.hex,
          seq: seq,
          readSequencePortable: true,
        );
    const old = 'clear-observed-post';
    const unseen = 'clear-not-yet-mirrored';
    const next = 'clear-arrived-during-outage';
    await a.storage.appendMessage(message(old, peer, now, 4));
    await a.storage.appendMessage(message(unseen, peer, now.add(decade), 5));
    await b.storage.appendMessage(message(old, peer, now.add(decade), 4));
    await b.storage.appendMessage(message(old, otherConversation, now, 4));
    await b.stop();
    await c.stop();
    final visible = (await a.storage.loadMessages(
      peer.hex,
    )).map((row) => row.id).toSet();

    sourceOffset = decade;
    var failed = false;
    a.messaging.publishObservedMessageDeletions = (_, _) async {
      failed = true;
      throw StateError('fixture own-device journal refusal');
    };
    await a.messaging.clearConversation(peer);
    await a.messaging.retryPendingMessageDeletions();
    expect(failed, isTrue);
    expect(await a.storage.loadMessages(peer.hex), isEmpty);
    expect(
      (await a.storage.pendingMessageDeletions())
          .where((row) => row.observedClear)
          .map((row) => row.messageId),
      unorderedEquals(visible),
    );
    await a.restart();
    final sourceGroups = a.groups!;
    final gid = NodeId.fromHex((await sourceGroups.deviceGroupIdHex())!);
    await waitUntil(() async {
      final events = await sourceGroups.deviceSyncState();
      return events.values
          .map(deviceMessageDeletionBatch)
          .whereType<({String peer, Set<String> ids})>()
          .any((batch) => batch.ids.containsAll([old, unseen]));
    }, what: 'the source restart publishes the pending exact clear');
    expect(await sourceGroups.compactStateLogs(gid), isNotNull);
    final snapshot = sourceGroups.snapshotJson(
      (await sourceGroups.load(gid))!,
      ownDevice: true,
      recipient: siblingDevice,
    );
    final saved = HiddenVolumeStorage.async(
      workerSpaceOpener('${b.dir.path}/store.hv'),
    );
    expect(await saved.open(password: b.password), isTrue);
    try {
      // The recipient already holds a different ID at a lower sender sequence
      // and an earlier calendar date when it eventually sees the clear.
      await saved.appendMessage(message(next, peer, now.subtract(decade), 2));
      final toml = (await saved.loadNodeConfig())!;
      final identity = EmbeddedNode.signMessage(toml, Uint8List(0));
      final groups = GroupService(
        saved,
        NativeGroupSigner(
          identityToml: toml,
          selfId: siblingIdentity,
          selfPubKey: identity.publicKey,
        ),
      )..myDevice = siblingDevice;
      try {
        expect(
          await groups.ingestSnapshot(
            snapshot,
            fromOwnDevice: true,
            sender: sourceDevice,
          ),
          isTrue,
        );
        expect(await saved.isMessageDeleted(peer.hex, old), isFalse);
      } finally {
        await groups.dispose();
      }
    } finally {
      await saved.close();
    }
    await a.stop();
    siblingOffset = -decade;
    await b.start();
    await waitUntil(
      () async =>
          await b.storage.isMessageDeleted(peer.hex, old) &&
          await b.storage.isMessageDeleted(peer.hex, unseen),
      what: 'the sibling replays persisted clear without either source online',
    );
    expect((await b.storage.loadMessages(peer.hex)).map((row) => row.id), [
      next,
    ]);
    expect(
      await b.storage.loadMessageById(otherConversation.hex, old),
      isNotNull,
    );
    expect(
      await b.messaging.applyMirroredMessage(
        peer: peer,
        msgId: unseen,
        direction: MessageDirection.incoming,
        body: 'late mirror after clear',
        tsMs: now.millisecondsSinceEpoch,
      ),
      isFalse,
    );
    E2eLog.line('COLD_OBSERVED_CLEAR_CLOCK_PASS');
  }, skip: gate.skip);

  test('local unsend survives journal refusal and source restart', () async {
    final fleet = await E2eFleet.start(
      gate: gate,
      labels: const ['A', 'B', 'C'],
    );
    addTearDown(() async {
      await fleet.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(
        fleet.devices.values.fold<int>(0, (n, d) => n + d.lateAsyncErrors),
        0,
      );
    });
    final evidence = Platform.environment['XVEIL_LOCAL_DELETE_EVIDENCE'];
    if (evidence != null) {
      await File(
        '$evidence/fleet-private.json',
      ).writeAsString(jsonEncode({'root': fleet.root.path, 'workerPid': pid}));
    }
    final a = fleet.a, b = fleet.b, c = fleet.c;
    await fleet.linkDevice(master: a, target: b);
    await fleet.introduce(a, c);
    await waitUntil(
      () async =>
          (await b.storage.getContact(c.identityNodeId))?.status ==
          ContactStatus.accepted,
      what: 'B has the accepted contact',
    );
    const body = 'local-delete-restart-fixture';
    expect(await a.messaging.sendText(c.identityNodeId, body), isTrue);
    final sent = (await a.storage.loadMessages(
      c.identityNodeId.hex,
    )).singleWhere((message) => message.body == body);
    await waitUntil(
      () async =>
          await b.storage.loadMessageById(c.identityNodeId.hex, sent.id) !=
              null &&
          await c.storage.loadMessageById(a.identityNodeId.hex, sent.id) !=
              null,
      what: 'B and C both hold the original message before deletion',
    );
    await b.stop();
    var refused = 0;
    a.messaging.onMessageDeleted = (_, _) async {
      refused++;
      throw StateError('fixture own-device journal refusal');
    };
    await expectLater(a.messaging.deleteForEveryone(sent.id), throwsStateError);
    expect(refused, greaterThanOrEqualTo(1));
    expect(
      await a.storage.loadMessageById(c.identityNodeId.hex, sent.id),
      isNull,
    );
    final pending = (await a.storage.pendingMessageDeletions()).single;
    expect(pending.messageId, sent.id);
    expect(pending.mirrorPending, isTrue);
    expect(pending.peerPending, isFalse);
    expect(
      (await a.groups!.deviceSyncState())[(DeviceSyncKind.msgGone, sent.id)],
      isNull,
    );
    await waitUntil(
      () => c.storage.isMessageDeleted(a.identityNodeId.hex, sent.id),
      what:
          'C receives the durable unsend while own-device publication refuses',
      timeout: const Duration(seconds: 45),
    );
    await c.stop();
    await a.restart();
    await waitUntil(
      () async =>
          (await a.groups!.deviceSyncState())[(
                DeviceSyncKind.msgGone,
                sent.id,
              )] !=
              null &&
          (await a.storage.pendingMessageDeletions()).isEmpty,
      what:
          'A publishes the committed deletion after restart without a source row',
      timeout: const Duration(seconds: 45),
    );
    await b.start();
    await waitUntil(
      () => b.storage.isMessageDeleted(c.identityNodeId.hex, sent.id),
      what: 'B recovers the deletion from A while C is offline',
      timeout: const Duration(minutes: 2),
    );
    await b.restart();
    expect(
      await b.storage.loadMessageById(c.identityNodeId.hex, sent.id),
      isNull,
    );
    expect(
      await b.storage.isMessageDeleted(c.identityNodeId.hex, sent.id),
      isTrue,
    );
    expect(await a.storage.pendingMessageDeletions(), isEmpty);
    expect(
      await b.storage.pendingMessageDeletions(),
      isEmpty,
      reason:
          'mirrored deletion must not create a new local publication intent',
    );
    if (evidence != null) {
      await File('$evidence/result.json').writeAsString(
        jsonEncode({
          'devices': 3,
          'same_identity_devices': 2,
          'initial_message_present_on_all': true,
          'publication_refusal_observed': refused > 0,
          'peer_unsend_independent_of_journal': true,
          'source_restart_recovered_without_message_row': true,
          'peer_offline_during_sibling_recovery': !c.up,
          'sibling_restart_retained_deletion': true,
          'pending_deletion_intents_after_recovery': 0,
          'mirror_echoes': 0,
        }),
      );
    }
  }, skip: gate.skip);
}
