import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/loopback_transport.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/message_deletion.dart';
import 'package:xveil/state/messaging.dart';

final _own = NodeId.fromHex('11' * 32);
final _first = NodeId.fromHex('22' * 32);
final _second = NodeId.fromHex('33' * 32);
const _id = 'local-fixture-row';

class _CountingStorage extends HiddenVolumeStorage {
  _CountingStorage(FakeKvLogStore store)
    : super(({required password, required bool create}) => store);

  int conversationScans = 0;
  int historyScans = 0;
  final pointReads = <(String, String)>[];

  @override
  Future<List<Conversation>> loadConversations() {
    conversationScans++;
    return super.loadConversations();
  }

  @override
  Future<List<Message>> loadMessages(String conversationId, {int? limit}) {
    historyScans++;
    return super.loadMessages(conversationId, limit: limit);
  }

  @override
  Future<Message?> loadMessageById(String conversationId, String messageId) {
    pointReads.add((conversationId, messageId));
    return super.loadMessageById(conversationId, messageId);
  }
}

class _LocalTransport extends LoopbackTransport {
  _LocalTransport() : super(localNodeId: _own);

  @override
  Future<void> send(
    NodeId dst,
    Uint8List payload, {
    bool anonymous = false,
  }) async {}
}

void main() {
  late _CountingStorage storage;
  late _LocalTransport transport;
  late MessagingService service;

  setUp(() async {
    storage = _CountingStorage(FakeKvLogStore());
    transport = _LocalTransport();
    service = MessagingService(transport, storage);
    await storage.open(password: 'fixture', createIfMissing: true);
    // Two independent conversations with a local fixture row ID. The
    // conversation is part of the storage key and is already known by the UI.
    for (final peer in [_first, _second]) {
      await storage.upsertContact(Contact(nodeId: peer));
      await storage.appendMessage(
        Message(
          id: _id,
          conversationId: peer.hex,
          direction: MessageDirection.outgoing,
          body: 'original ${peer.short}',
          timestamp: DateTime.utc(2026),
          status: MessageStatus.delivered,
          author: _own.hex,
        ),
      );
    }
    storage.conversationScans = 0;
    storage.historyScans = 0;
    storage.pointReads.clear();
  });

  tearDown(() async {
    await service.dispose();
    await transport.dispose();
    await storage.close();
  });

  void expectScopedReads(NodeId peer) {
    expect(storage.conversationScans, 0);
    expect(storage.historyScans, 0);
    expect(storage.pointReads, isNotEmpty);
    expect(storage.pointReads.every((pair) => pair.$1 == peer.hex), isTrue);
  }

  test(
    'edit reads the named row without projecting any chat history',
    () async {
      await service.editOwnMessage(_id, 'changed', conversationId: _second.hex);
      expectScopedReads(_second);
      expect(
        (await storage.loadMessageById(_first.hex, _id))!.body,
        'original ${_first.short}',
      );
      expect(
        (await storage.loadMessageById(_second.hex, _id))!.body,
        'changed',
      );
    },
  );

  for (final everyone in [false, true]) {
    test(
      'deletion is scoped without history scans, everyone=$everyone',
      () async {
        if (everyone) {
          await service.deleteForEveryone(_id, conversationId: _second.hex);
        } else {
          await service.deleteMessageLocally(_id, conversationId: _second.hex);
        }
        expectScopedReads(_second);
        expect(await storage.loadMessageById(_first.hex, _id), isNotNull);
        expect(await storage.loadMessageById(_second.hex, _id), isNull);
      },
    );
  }

  test(
    'a missing row does not cause fallback to another conversation',
    () async {
      final missing = NodeId.fromHex('44' * 32);
      await service.editOwnMessage(
        _id,
        'should not appear',
        conversationId: missing.hex,
      );
      await service.deleteMessageLocally(_id, conversationId: missing.hex);
      expectScopedReads(missing);
      expect(
        (await storage.loadMessageById(_first.hex, _id))!.body,
        'original ${_first.short}',
      );
      expect(
        (await storage.loadMessageById(_second.hex, _id))!.body,
        'original ${_second.short}',
      );
    },
  );

  test('legacy callers with only a row ID still work', () async {
    await service.editOwnMessage(_id, 'legacy edit');
    expect(storage.conversationScans, greaterThan(0));
    expect(storage.historyScans, greaterThan(0));
    final one = await storage.loadMessageById(_first.hex, _id);
    final two = await storage.loadMessageById(_second.hex, _id);
    expect(
      [one!.body, two!.body].where((body) => body == 'legacy edit').length,
      1,
    );
  });

  test(
    'retry of a scoped deletion recovers only that committed intent',
    () async {
      final published = <String>[];
      service.onMessageDeleted = (peer, _) => published.add(peer.hex);
      // Let the automatic initial recovery complete while there is no work.
      await service.retryPendingMessageDeletions();
      for (final peer in [_first, _second]) {
        await storage.deleteMessage(
          peer.hex,
          _id,
          intent: MessageDeletionIntent.devices,
        );
      }
      expect((await storage.pendingMessageDeletions(messageId: _id)).length, 2);
      final scoped = await storage.pendingMessageDeletions(
        conversationId: _second.hex,
        messageId: _id,
      );
      expect(scoped.single.conversationId, _second.hex);
      expect(
        await storage.pendingMessageDeletions(
          conversationId: _second.hex,
          messageId: _id,
          includeMirrorOnly: false,
        ),
        isEmpty,
      );
      expect(
        await storage.pendingMessageDeletions(
          conversationId: _second.hex,
          messageId: _id,
          limit: 0,
        ),
        isEmpty,
      );
      storage.conversationScans = 0;
      storage.historyScans = 0;
      storage.pointReads.clear();
      await service.deleteMessageLocally(_id, conversationId: _second.hex);
      expectScopedReads(_second);
      expect(published, [_second.hex]);
      final left = await storage.pendingMessageDeletions(messageId: _id);
      expect(left.single.conversationId, _first.hex);
    },
  );
}
