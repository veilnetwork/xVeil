import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/kv_log_store.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/cloud.dart';
import 'package:xveil/domain/identity.dart';
import 'package:xveil/domain/roster.dart';

NodeId _id(int seed) => NodeId(Uint8List.fromList(List.filled(32, seed)));

Message _localRow(
  String id,
  String conv, {
  String author = 'local-author',
  int? seq,
}) => Message(
  id: id,
  conversationId: conv,
  direction: MessageDirection.outgoing,
  body: id,
  timestamp: DateTime(2020),
  author: author,
  seq: seq,
);

bool _appendsId(List<KvLogOp> ops, String id) => ops
    .whereType<AppendLogOp>()
    .any((op) => (jsonDecode(utf8.decode(op.payload)) as Map)['id'] == id);

class _ControlledCommits extends SyncWrappedAsyncKvLogStore {
  _ControlledCommits(super.inner);
  Future<void> Function(List<KvLogOp>)? beforeCommit;
  Future<void> Function(int namespace)? afterLogRead;

  @override
  Future<int> commit(List<KvLogOp> ops) async {
    await beforeCommit?.call(ops);
    return super.commit(ops);
  }

  @override
  Future<List<KvLogEntry>> iterLogRange({
    required int namespace,
    int? start,
    int? end,
    required int limit,
  }) async {
    final rows = await super.iterLogRange(
      namespace: namespace,
      start: start,
      end: end,
      limit: limit,
    );
    await afterLogRead?.call(namespace);
    return rows;
  }
}

class _CountingBlobMetaStore extends FakeKvLogStore {
  int blobMetaReads = 0;

  @override
  Uint8List? get(int namespace, Uint8List key) {
    if (namespace == Ns.settings &&
        utf8.decode(key, allowMalformed: true).startsWith('ondisk:')) {
      blobMetaReads++;
    }
    return super.get(namespace, key);
  }
}

Message _msg({
  required String conv,
  required MessageDirection dir,
  required String body,
  required DateTime ts,
}) => Message(
  id: '$body-${ts.millisecondsSinceEpoch}',
  conversationId: conv,
  direction: dir,
  body: body,
  timestamp: ts,
);

void main() {
  late FakeKvLogStore store;
  late HiddenVolumeStorage storage;

  setUp(() async {
    store = FakeKvLogStore();
    storage = HiddenVolumeStorage(
      ({required Uint8List password, required bool create}) =>
          password.isEmpty ? null : store,
    );
    await storage.open(password: 'pw', createIfMissing: true);
  });

  test(
    'retry and inventory projections exclude unnecessary history and stay current',
    () async {
      final a = _id(2), b = _id(3), c = _id(4);
      await storage.upsertContact(Contact(nodeId: a));
      await storage.upsertContact(Contact(nodeId: c));
      await storage.appendMessage(_localRow('sent1', a.hex));
      await storage.appendMessage(_localRow('sent2', a.hex));
      await storage.appendMessage(
        _msg(
          conv: b.hex,
          dir: MessageDirection.incoming,
          body: 'received',
          ts: DateTime(2020),
        ),
      );
      await storage.markMessageStatus(a.hex, 'sent1', MessageStatus.delivered);
      expect((await storage.loadPendingRetryMessages(a.hex)).map((m) => m.id), [
        'sent2',
      ]);
      expect(await storage.loadPendingRetryMessages(b.hex), isEmpty);
      expect((await storage.loadHistoryConversationIds()).toSet(), {a, b, c});
      await storage.markMessageStatus(a.hex, 'sent2', MessageStatus.delivered);
      expect(await storage.loadPendingRetryMessages(a.hex), isEmpty);
      await storage.appendMessage(_localRow('sent3', a.hex));
      expect((await storage.loadPendingRetryMessages(a.hex)).map((m) => m.id), [
        'sent3',
      ]);
    },
  );

  test(
    'conversation history and edit projections stay fresh across mutations',
    () async {
      final a = _id(2).hex, b = _id(3).hex;
      await storage.appendMessage(_localRow('a1', a));
      await storage.appendMessage(_localRow('b1', b));
      await storage.appendMessage(_localRow('a2', a));
      expect((await storage.loadMessageRows(a)).map((m) => m.id), ['a1', 'a2']);
      expect((await storage.loadMessageRows(b)).map((m) => m.id), ['b1']);
      (await storage.loadMessageRows(a)).clear();
      expect(await storage.loadMessageRows(a), hasLength(2));
      expect(await storage.editSeqs(a), isEmpty);
      expect(await storage.editSeqs(b), isEmpty);
      await storage.editMessage(a, 'a1', 'edited', seq: 3);
      expect((await storage.loadMessageRows(a)).first.body, 'edited');
      expect(await storage.editSeqs(a), {'a1': 3});
      (await storage.editSeqs(a)).clear();
      expect(await storage.editSeqs(a), {'a1': 3});
      expect(await storage.editSeqs(b), isEmpty);
      await storage.markMessageStatus(b, 'b1', MessageStatus.delivered);
      expect(
        (await storage.loadMessageRows(b)).single.status,
        MessageStatus.delivered,
      );
      await storage.deleteMessage(a, 'a1');
      expect((await storage.loadMessageRows(a)).map((m) => m.id), ['a2']);
      await storage.appendMessage(_localRow('b2', b));
      expect((await storage.loadMessageRows(b)).map((m) => m.id), ['b1', 'b2']);
    },
  );
  test(
    'eraseSpace forensically clears the identity, messages, and contacts',
    () async {
      await storage.saveProfile(UserProfile(displayName: 'Gone'));
      await storage.upsertContact(Contact(nodeId: _id(2)));
      await storage.appendMessage(
        _msg(
          conv: _id(2).hex,
          dir: MessageDirection.incoming,
          body: 'secret',
          ts: DateTime(2026, 5, 1),
        ),
      );
      expect(await storage.loadProfile(), isNotNull);
      expect((await storage.loadMessages(_id(2).hex)).isNotEmpty, isTrue);

      await storage.eraseSpace();

      expect(await storage.loadProfile(), isNull);
      expect(await storage.loadMessages(_id(2).hex), isEmpty);
      expect(await storage.getContact(_id(2)), isNull);
      expect(await storage.loadConversations(), isEmpty);
    },
  );

  test('a pinned conversation sorts above more-recent unpinned ones', () async {
    // Two contacts: _id(2) has the newer message, _id(3) is pinned but older.
    await storage.upsertContact(Contact(nodeId: _id(2)));
    await storage.upsertContact(Contact(nodeId: _id(3), pinned: true));
    await storage.appendMessage(
      _msg(
        conv: _id(3).hex,
        dir: MessageDirection.incoming,
        body: 'older-pinned',
        ts: DateTime(2026, 5, 1),
      ),
    );
    await storage.appendMessage(
      _msg(
        conv: _id(2).hex,
        dir: MessageDirection.incoming,
        body: 'newer-unpinned',
        ts: DateTime(2026, 5, 9),
      ),
    );

    final convs = await storage.loadConversations();
    expect(
      convs.first.peer.nodeId,
      _id(3),
      reason: 'the pinned conversation must lead despite its older message',
    );
    expect(convs.first.peer.pinned, isTrue);

    // Unpinning restores recency order (newer conversation leads).
    await storage.upsertContact(Contact(nodeId: _id(3), pinned: false));
    final after = await storage.loadConversations();
    expect(after.first.peer.nodeId, _id(2));
  });

  test(
    'timed mentions-only notification policy round-trips encrypted',
    () async {
      final until = DateTime.utc(2026, 7, 23, 8);
      await storage.upsertContact(
        Contact(
          nodeId: _id(4),
          mutedUntil: until,
          notificationMuteMode: NotificationMuteMode.mentionsOnly,
        ),
      );

      final restored = (await storage.getContact(_id(4)))!;
      expect(restored.mutedUntil?.isAtSameMomentAs(until), isTrue);
      expect(restored.notificationMuteMode, NotificationMuteMode.mentionsOnly);
    },
  );

  test(
    'clearMessages erases history but KEEPS the contact and chat-list entry',
    () async {
      await storage.upsertContact(
        Contact(nodeId: _id(2), status: ContactStatus.accepted),
      );
      await storage.appendMessage(
        _msg(
          conv: _id(2).hex,
          dir: MessageDirection.incoming,
          body: 'one',
          ts: DateTime(2026, 5, 1),
        ),
      );
      await storage.appendMessage(
        _msg(
          conv: _id(2).hex,
          dir: MessageDirection.outgoing,
          body: 'two',
          ts: DateTime(2026, 5, 2),
        ),
      );
      expect((await storage.loadMessages(_id(2).hex)).length, 2);

      await storage.clearMessages(_id(2));

      // Messages gone, contact + conversation kept (chat stays, emptied).
      expect(await storage.loadMessages(_id(2).hex), isEmpty);
      final contact = await storage.getContact(_id(2));
      expect(contact, isNotNull);
      expect(contact!.status, ContactStatus.accepted);
      expect((await storage.loadConversations()).length, 1);

      // Cleared messages must not resurrect on a re-delivery (deniable erase).
      expect(
        await storage.isMessageDeleted(
          _id(2).hex,
          'one-${DateTime(2026, 5, 1).millisecondsSinceEpoch}',
        ),
        isTrue,
      );
    },
  );

  test(
    'concurrent local appends allocate unique gap-free stream positions',
    () async {
      final conv = _id(2).hex;
      final rows = await Future.wait([
        for (var i = 0; i < 16; i++)
          storage.appendMessage(
            Message(
              id: 'concurrent-local-$i',
              conversationId: conv,
              direction: MessageDirection.outgoing,
              body: '$i',
              timestamp: DateTime(2026, 10, 27, 0, 0, i),
              author: 'local-author',
            ),
          ),
      ]);
      expect(rows.map((m) => m.seq).toSet(), {for (var i = 1; i <= 16; i++) i});
      expect((await storage.loadMessages(conv)).length, 16);
      final reopened = HiddenVolumeStorage(
        ({required Uint8List password, required bool create}) => store,
      );
      await reopened.open(password: 'pw');
      final next = await reopened.appendMessage(
        Message(
          id: 'after-reopen',
          conversationId: conv,
          direction: MessageDirection.outgoing,
          body: 'next',
          timestamp: DateTime(2026, 10, 27, 0, 1),
          author: 'local-author',
        ),
      );
      expect(next.seq, 17);
    },
  );

  test('local edits and appends share the sequence allocation lane', () async {
    final conv = _id(2).hex;
    await storage.appendMessage(_localRow('original', conv));
    final pending = [
      for (var i = 0; i < 8; i++)
        storage.appendMessage(_localRow('mixed-$i', conv)),
    ];
    final edit = storage.editMessage(conv, 'original', 'edited');
    final rows = await Future.wait(pending);
    final editSeq = await edit;
    expect(
      {for (final row in rows) row.seq, editSeq},
      {for (var seq = 2; seq <= 10; seq++) seq},
    );
    expect((await storage.loadMessageById(conv, 'original'))!.body, 'edited');
    expect(
      (await storage.conversationSync(conv)).highWater['local-author'],
      10,
    );
  });

  test(
    'a queued local clear covers preceding appends before taking its seq',
    () async {
      final peer = _id(2), conv = _id(2).hex;
      final posts = [
        for (var i = 0; i < 4; i++)
          storage.appendMessage(_localRow('before-clear-$i', conv)),
      ];
      final clearing = storage.emitClearConversation(peer, 'local-author');
      expect((await Future.wait(posts)).map((m) => m.seq).toSet(), {
        1,
        2,
        3,
        4,
      });
      final clear = await clearing;
      expect(clear.seq, 5);
      expect(clear.watermark['local-author'], 4);
      expect(await storage.loadMessages(conv), isEmpty);
      expect(
        (await storage.conversationSync(conv)).highWater['local-author'],
        5,
      );
      expect(
        (await storage.appendMessage(_localRow('after-clear', conv))).seq,
        6,
      );
    },
  );

  test(
    'a failed sequence commit does not strand the queued successor',
    () async {
      final controlled = _ControlledCommits(FakeKvLogStore());
      final backend = HiddenVolumeStorage.async(
        ({required Uint8List password, required bool create}) async =>
            controlled,
      );
      await backend.open(password: 'pw');
      addTearDown(backend.close);
      final conv = _id(2).hex;
      controlled.beforeCommit = (ops) async {
        if (_appendsId(ops, 'failed')) {
          throw StateError('injected atomic failure');
        }
      };
      final failure = expectLater(
        backend.appendMessage(_localRow('failed', conv)),
        throwsStateError,
      );
      final next = backend.appendMessage(_localRow('successor', conv));
      await failure;
      expect((await next).seq, 1);
      expect((await backend.loadMessages(conv)).map((m) => m.id), [
        'successor',
      ]);
      expect(
        (await backend.appendMessage(_localRow('after-success', conv))).seq,
        2,
      );
    },
  );

  test(
    'a stalled sequence commit leaves other conversations and authors free',
    () async {
      final controlled = _ControlledCommits(FakeKvLogStore());
      final backend = HiddenVolumeStorage.async(
        ({required Uint8List password, required bool create}) async =>
            controlled,
      );
      await backend.open(password: 'pw');
      addTearDown(backend.close);
      final conv = _id(2).hex;
      // Publish the shard marker first: its own first-commit barrier is separate.
      await backend.appendMessage(
        _localRow('seed', conv, author: 'seed', seq: 1),
      );
      final entered = Completer<void>(), release = Completer<void>();
      controlled.beforeCommit = (ops) async {
        if (_appendsId(ops, 'held')) {
          entered.complete();
          await release.future;
        }
      };
      final first = backend.appendMessage(_localRow('held', conv));
      await entered.future.timeout(const Duration(seconds: 2));
      var secondFinished = false;
      final second = backend.appendMessage(_localRow('same-stream', conv)).then(
        (m) {
          secondFinished = true;
          return m;
        },
      );
      try {
        final others = await Future.wait([
          backend.appendMessage(_localRow('other-conversation', _id(3).hex)),
          backend.appendMessage(
            _localRow('other-author', conv, author: 'other'),
          ),
        ]).timeout(const Duration(seconds: 2));
        expect(others.map((m) => m.seq), [1, 1]);
        expect(secondFinished, isFalse);
      } finally {
        release.complete();
        expect((await first).seq, 1);
        expect((await second).seq, 2);
      }
    },
  );

  for (final maintenance in ['close', 'erase']) {
    test(
      '$maintenance drains accepted sequence writes and refuses new ones',
      () async {
        final controlled = _ControlledCommits(FakeKvLogStore());
        final backend = HiddenVolumeStorage.async(
          ({required Uint8List password, required bool create}) async =>
              controlled,
        );
        await backend.open(password: 'pw');
        addTearDown(backend.close);
        final conv = _id(2).hex;
        await backend.appendMessage(
          _localRow('seed', conv, author: 'seed', seq: 1),
        );
        final entered = Completer<void>(), release = Completer<void>();
        controlled.beforeCommit = (ops) async {
          if (_appendsId(ops, 'held')) {
            entered.complete();
            await release.future;
          }
        };
        final first = backend.appendMessage(_localRow('held', conv));
        await entered.future.timeout(const Duration(seconds: 2));
        final queued = backend.appendMessage(_localRow('queued', conv));
        var maintenanceFinished = false;
        final done =
            (maintenance == 'close' ? backend.close() : backend.eraseSpace())
                .then((_) => maintenanceFinished = true);
        try {
          await expectLater(
            backend
                .appendMessage(_localRow('too-late', conv))
                .timeout(const Duration(seconds: 2)),
            throwsStateError,
          );
          expect(maintenanceFinished, isFalse);
        } finally {
          release.complete();
          await first;
          await queued;
          await done;
        }
        if (maintenance == 'close') {
          expect(backend.isOpen, isFalse);
          await backend.open(password: 'pw');
          expect((await backend.loadMessages(conv)).map((m) => m.id).toSet(), {
            'seed',
            'held',
            'queued',
          });
          expect((await backend.appendMessage(_localRow('next', conv))).seq, 3);
        } else {
          expect(await backend.loadMessages(conv), isEmpty);
          expect(
            (await backend.appendMessage(_localRow('fresh', conv))).seq,
            1,
          );
        }
      },
    );
  }

  for (final warm in [false, true]) {
    test(
      'out-of-order commits preserve cursor and rows (warm=$warm)',
      () async {
        final disk = FakeKvLogStore();
        final controlled = _ControlledCommits(disk);
        final backend = HiddenVolumeStorage.async(
          ({required Uint8List password, required bool create}) async =>
              controlled,
        );
        await backend.open(password: 'pw');
        addTearDown(backend.close);
        await backend.appendMessage(_localRow('seed', 'seed-conversation'));
        final entered = Completer<void>(), release = Completer<void>();
        controlled.beforeCommit = (ops) async {
          if (_appendsId(ops, 'held')) {
            entered.complete();
            await release.future;
          }
        };
        final held = backend.appendMessage(_localRow('held', 'A'));
        await entered.future.timeout(const Duration(seconds: 2));
        try {
          await backend.appendMessage(_localRow('later', 'B'));
          if (warm) {
            expect((await backend.loadMessages('B')).single.id, 'later');
            // A full replay after the late commit must retain edit winners too.
            await backend.editMessage('B', 'later', 'edited');
            expect((await backend.loadMessages('B')).single.body, 'edited');
          }
        } finally {
          release.complete();
          await held;
        }
        final cursor = int.parse(
          utf8.decode(
            disk.get(
              Ns.settings,
              Uint8List.fromList(utf8.encode('msg_next_id')),
            )!,
          ),
        );
        final records = disk.iterLogRange(
          namespace: Ns.messageLogShardFirst,
          limit: 100,
        );
        expect(records.every((row) => row.logId < cursor), isTrue);
        expect((await backend.loadMessages('A')).single.id, 'held');
        if (warm) {
          expect((await backend.loadMessages('B')).single.body, 'edited');
        }
        final oldIds = records.map((row) => row.logId).toSet();
        await backend.close();
        await backend.open(password: 'pw');
        await backend.appendMessage(_localRow('after-reopen', 'A'));
        expect((await backend.loadMessages('A')).map((row) => row.id).toSet(), {
          'held',
          'after-reopen',
        });
        final newIds = disk
            .iterLogRange(namespace: Ns.messageLogShardFirst, limit: 100)
            .map((r) => r.logId)
            .toSet();
        expect(newIds.containsAll(oldIds), isTrue);
        expect(newIds.length, oldIds.length + 1);
      },
    );
  }

  test(
    'commit during a snapshot read remains visible on the next read',
    () async {
      final controlled = _ControlledCommits(FakeKvLogStore());
      final backend = HiddenVolumeStorage.async(
        ({required Uint8List password, required bool create}) async =>
            controlled,
      );
      await backend.open(password: 'pw');
      addTearDown(backend.close);
      await backend.appendMessage(_localRow('seed', 'seed'));
      await backend.loadMessages('seed');
      final writeEntered = Completer<void>(), releaseWrite = Completer<void>();
      controlled.beforeCommit = (ops) async {
        if (_appendsId(ops, 'held')) {
          writeEntered.complete();
          await releaseWrite.future;
        }
      };
      final held = backend.appendMessage(_localRow('held', 'A'));
      await writeEntered.future.timeout(const Duration(seconds: 2));
      await backend.appendMessage(_localRow('later', 'B'));
      final readEntered = Completer<void>(), releaseRead = Completer<void>();
      controlled.afterLogRead = (namespace) async {
        if (namespace == Ns.messageLogShardFirst && !readEntered.isCompleted) {
          readEntered.complete();
          await releaseRead.future;
        }
      };
      final reading = backend.loadMessages('B');
      try {
        await readEntered.future.timeout(const Duration(seconds: 2));
        releaseWrite.complete();
        await held;
      } finally {
        if (!releaseWrite.isCompleted) releaseWrite.complete();
        releaseRead.complete();
        await held;
      }
      expect((await reading).single.id, 'later');
      expect((await backend.loadMessages('A')).single.id, 'held');
    },
  );

  test(
    'failed durable reservation can retry without publishing a row',
    () async {
      final disk = FakeKvLogStore();
      final controlled = _ControlledCommits(disk);
      final backend = HiddenVolumeStorage.async(
        ({required Uint8List password, required bool create}) async =>
            controlled,
      );
      await backend.open(password: 'pw');
      addTearDown(backend.close);
      controlled.beforeCommit = (ops) async {
        if (ops.whereType<PutOp>().any(
          (op) =>
              op.namespace == Ns.settings &&
              utf8.decode(op.key) == 'msg_next_id',
        )) {
          throw StateError('injected reservation refusal');
        }
      };
      await expectLater(
        backend.appendMessage(_localRow('refused', 'A')),
        throwsStateError,
      );
      expect(await backend.loadMessages('A'), isEmpty);
      controlled.beforeCommit = null;
      expect((await backend.appendMessage(_localRow('retry', 'A'))).seq, 1);
      expect((await backend.loadMessages('A')).single.id, 'retry');
    },
  );

  test(
    'chunked outbox and concurrent streams reserve disjoint durable ranges',
    () async {
      final wire = Uint8List.fromList(List.generate(16000, (i) => i % 251));
      await Future.wait([
        storage.enqueueOutboxFrame('large', 'peer', wire),
        for (var i = 0; i < 24; i++)
          storage.appendMessage(_localRow('range-$i', 'conv-$i')),
      ]);
      await storage.close();
      await storage.open(password: 'pw');
      expect((await storage.pendingOutboxFrames()).single.wire, wire);
      for (var i = 0; i < 24; i++) {
        expect((await storage.loadMessages('conv-$i')).single.id, 'range-$i');
      }
      final logIds = [
        ...store.iterLogRange(namespace: Ns.outbox, limit: 100),
        ...store.iterLogRange(namespace: Ns.messageLogShardFirst, limit: 100),
      ].map((row) => row.logId).toList();
      expect(logIds.toSet().length, logIds.length);
      expect(logIds.length, greaterThan(32));
    },
  );

  test(
    'appended rows carry (author, seq) with independent per-author gap-free seq',
    () async {
      final c = _id(7).hex;
      // A bare row (no author) defaults its author to the conversation peer and
      // is assigned the next per-(conv,author) seq.
      await storage.appendMessage(
        Message(
          id: 'p0',
          conversationId: c,
          direction: MessageDirection.incoming,
          body: 'p0',
          timestamp: DateTime(2026, 6, 1, 0, 0),
        ),
      );
      // Two explicit authors in the SAME conversation get INDEPENDENT, gap-free
      // streams (event-log §15.4 R4/R10).
      Message ev(String id, String author, DateTime ts) => Message(
        id: id,
        conversationId: c,
        direction: MessageDirection.outgoing,
        body: id,
        timestamp: ts,
        author: author,
      );
      await storage.appendMessage(ev('a1', 'AAAA', DateTime(2026, 6, 1, 0, 1)));
      await storage.appendMessage(ev('b1', 'BBBB', DateTime(2026, 6, 1, 0, 2)));
      await storage.appendMessage(ev('a2', 'AAAA', DateTime(2026, 6, 1, 0, 3)));

      final msgs = {for (final m in await storage.loadMessages(c)) m.id: m};
      expect(msgs['p0']!.author, c); // defaulted to the peer
      expect(msgs['p0']!.seq, 1); // first in (c, c)
      expect(msgs['a1']!.author, 'AAAA');
      expect(msgs['a1']!.seq, 1); // first in (c, AAAA)
      expect(msgs['a2']!.seq, 2); // second in (c, AAAA) — gap-free
      expect(msgs['b1']!.author, 'BBBB');
      expect(msgs['b1']!.seq, 1); // first in (c, BBBB) — independent stream
    },
  );

  test(
    'edit retains every version as history; the fold shows the latest',
    () async {
      final c = _id(8).hex;
      await storage.appendMessage(
        Message(
          id: 'h1',
          conversationId: c,
          direction: MessageDirection.outgoing,
          body: 'v1',
          timestamp: DateTime(2026, 6, 1, 0, 0),
          author: 'ME',
        ),
      );
      await storage.editMessage(c, 'h1', 'v2');
      await storage.editMessage(c, 'h1', 'v3');

      // Display (fold) shows only the latest, flagged edited.
      final current = (await storage.loadMessages(c)).single;
      expect(current.body, 'v3');
      expect(current.edited, isTrue);

      // History retains every version, oldest-first, with the original flagged.
      final hist = await storage.loadMessageHistory(c, 'h1');
      expect(hist.map((v) => v.body).toList(), ['v1', 'v2', 'v3']);
      expect(hist.first.isOriginal, isTrue);
      expect(hist[1].isOriginal, isFalse);
      expect(hist.last.isOriginal, isFalse);
      expect(hist.every((v) => v.author == 'ME'), isTrue);

      // A deleted message exposes no history.
      await storage.deleteMessage(c, 'h1');
      expect(await storage.loadMessageHistory(c, 'h1'), isEmpty);
    },
  );

  test(
    'pruneConversation deletes by ORIGINAL post time even if edited recently',
    () async {
      final c = _id(9).hex;
      final now = DateTime.now();
      // Posted 200 days ago, then edited "now" — the recent edit must NOT save it.
      await storage.appendMessage(
        Message(
          id: 'old',
          conversationId: c,
          direction: MessageDirection.outgoing,
          body: 'old-v1',
          timestamp: now.subtract(const Duration(days: 200)),
          author: 'ME',
        ),
      );
      await storage.editMessage(c, 'old', 'old-v2');
      await storage.appendMessage(
        Message(
          id: 'recent',
          conversationId: c,
          direction: MessageDirection.outgoing,
          body: 'recent',
          timestamp: now.subtract(const Duration(days: 5)),
          author: 'ME',
        ),
      );
      expect((await storage.loadMessages(c)).length, 2);

      final pruned = await storage.pruneConversation(NodeId.fromHex(c), 90);
      expect(pruned, 1); // only the 200-day-old one, despite the recent edit

      final left = await storage.loadMessages(c);
      expect(left.single.id, 'recent');
      expect(await storage.isMessageDeleted(c, 'old'), isTrue);
      // Its retained edit history is scrubbed too (forensic).
      expect(await storage.loadMessageHistory(c, 'old'), isEmpty);

      // Unlimited (<=0) is a no-op.
      expect(await storage.pruneConversation(NodeId.fromHex(c), 0), 0);
      expect((await storage.loadMessages(c)).length, 1);
    },
  );

  test(
    'loadMessages limit returns the most-recent window, oldest-first',
    () async {
      final c = _id(3).hex;
      for (var i = 0; i < 10; i++) {
        await storage.appendMessage(
          _msg(
            conv: c,
            dir: MessageDirection.outgoing,
            body: 'p$i',
            ts: DateTime(2026, 6, 1, 0, i),
          ),
        );
      }
      // No limit → the whole conversation, oldest-first.
      expect((await storage.loadMessages(c)).map((m) => m.body), [
        'p0',
        'p1',
        'p2',
        'p3',
        'p4',
        'p5',
        'p6',
        'p7',
        'p8',
        'p9',
      ]);
      // limit < count → the LATEST `limit`, still oldest-first within the window.
      expect((await storage.loadMessages(c, limit: 3)).map((m) => m.body), [
        'p7',
        'p8',
        'p9',
      ]);
      // limit >= count → the whole conversation (no truncation).
      expect((await storage.loadMessages(c, limit: 100)).length, 10);
      // A grown window ("load earlier") reveals older messages from the tail.
      expect(
        (await storage.loadMessages(c, limit: 6)).map((m) => m.body).first,
        'p4',
      );
    },
  );

  for (final secondSeq in [3, 4, 5]) {
    test(
      'same-ms order survives identity folding (seq 4 and $secondSeq)',
      () async {
        final time = DateTime.utc(2026, 12, 20);
        for (final folded in [false, true]) {
          final c = _id(folded ? 7 : 8).hex;
          for (final (id, device, seq) in [('z', 1, 4), ('a', 2, secondSeq)]) {
            await storage.appendMessage(
              Message(
                id: id,
                conversationId: c,
                direction: folded
                    ? MessageDirection.incoming
                    : MessageDirection.outgoing,
                body: id,
                timestamp: time,
                author: _id(folded ? 9 : device).hex,
                seq: seq,
              ),
            );
          }
          expect(
            (await storage.loadMessages(c)).map((m) => m.id),
            secondSeq == 5 ? ['z', 'a'] : ['a', 'z'],
          );
        }
      },
    );
  }

  test('same-author timestamp ties prefer sequence over id', () async {
    final c = _id(4).hex;
    final ts = DateTime(2026, 7, 1, 12);
    // Both default to the conversation author. Sequence 1 leads even
    // though its ID sorts after the ID at sequence 2.
    await storage.appendMessage(
      _msg(conv: c, dir: MessageDirection.outgoing, body: 'zzz', ts: ts),
    );
    await storage.appendMessage(
      _msg(conv: c, dir: MessageDirection.incoming, body: 'aaa', ts: ts),
    );
    expect((await storage.loadMessages(c)).map((m) => m.body), ['zzz', 'aaa']);
  });

  test(
    'display order floors each author monotonically by seq — a past-skewed ts '
    'cannot reorder a later same-author message before an earlier one',
    () async {
      final c = _id(5).hex;
      final author = _id(
        30,
      ).hex; // a peer author with wire-carried (author, seq)
      Message ev(int seq, String body, DateTime ts) => Message(
        id: 'm$seq',
        conversationId: c,
        direction: MessageDirection.incoming,
        body: body,
        timestamp: ts,
        author: author,
        seq: seq,
      );
      // seq 2 carries an EARLIER (skewed-into-the-past) timestamp than seq 1.
      // A bare-timestamp sort would float it ABOVE seq 1; the author-monotone
      // floor keeps causal (seq) order: 1 then 2.
      await storage.appendMessage(ev(1, 'first', DateTime(2026, 7, 1, 12, 0)));
      await storage.appendMessage(ev(2, 'second', DateTime(2020, 1, 1)));
      expect((await storage.loadMessages(c)).map((m) => m.body), [
        'first',
        'second',
      ]);
    },
  );

  test(
    'two devices of one identity under one author are shown by time, not '
    'lifted by each other\'s seqs',
    () async {
      // Each device numbers its own messages from 1; the counterpart files
      // them all under the identity. Floored by seq, device B's fresh seq 2
      // lifted device A's older seq 3..4 above itself.
      final c = _id(7).hex;
      final identity = _id(33).hex;
      Message ev(String id, int seq, DateTime ts) => Message(
        id: id,
        conversationId: c,
        direction: MessageDirection.incoming,
        body: id,
        timestamp: ts,
        author: identity,
        seq: seq,
      );
      final day = DateTime(2026, 9, 26, 10);
      await storage.appendMessage(ev('a1', 1, day));
      await storage.appendMessage(ev('a2', 2, day.add(const Duration(minutes: 1))));
      await storage.appendMessage(ev('a3', 3, day.add(const Duration(minutes: 2))));
      await storage.appendMessage(ev('a4', 4, day.add(const Duration(minutes: 3))));
      final next = day.add(const Duration(days: 1));
      await storage.appendMessage(ev('b1', 1, next));
      await storage.appendMessage(ev('b2', 2, next.add(const Duration(minutes: 1))));
      expect((await storage.loadMessages(c)).map((m) => m.body), [
        'a1',
        'a2',
        'a3',
        'a4',
        'b1',
        'b2',
      ]);
    },
  );

  test('honest timestamps from two authors still interleave by time', () async {
    final c = _id(6).hex;
    final me = _id(31).hex;
    final them = _id(32).hex;
    Message ev(String who, int seq, String body, DateTime ts) => Message(
      id: '$who$seq',
      conversationId: c,
      direction: MessageDirection.incoming,
      body: body,
      timestamp: ts,
      author: who,
      seq: seq,
    );
    // Two authors, interleaved honest times — the floor leaves honest order be.
    await storage.appendMessage(ev(me, 1, 'a@10:00', DateTime(2026, 7, 1, 10)));
    await storage.appendMessage(
      ev(them, 1, 'b@10:05', DateTime(2026, 7, 1, 10, 5)),
    );
    await storage.appendMessage(
      ev(me, 2, 'a@10:10', DateTime(2026, 7, 1, 10, 10)),
    );
    expect((await storage.loadMessages(c)).map((m) => m.body), [
      'a@10:00',
      'b@10:05',
      'a@10:10',
    ]);
  });

  test(
    'incremental log fold matches a full scan across appends + status reads',
    () async {
      final a = _id(1).hex; // conversation A (interleaved with B in the log)
      final b = _id(2).hex;
      for (var i = 0; i < 5; i++) {
        await storage.appendMessage(
          _msg(
            conv: i.isEven ? a : b,
            dir: MessageDirection.outgoing,
            body: 'm$i',
            ts: DateTime(2026, 5, 1, 0, i),
          ),
        );
      }
      // Initial fold.
      expect((await storage.loadMessages(a)).map((m) => m.body), [
        'm0',
        'm2',
        'm4',
      ]);
      // A status flip + a new append → exercised as INCREMENTAL folds (the read
      // above already advanced the watermark).
      final m0Id = (await storage.loadMessages(a)).first.id;
      await storage.markMessageStatus(a, m0Id, MessageStatus.delivered);
      await storage.appendMessage(
        _msg(
          conv: a,
          dir: MessageDirection.outgoing,
          body: 'm5',
          ts: DateTime(2026, 5, 1, 0, 5),
        ),
      );
      final after = await storage.loadMessages(a);
      expect(after.map((m) => m.body), ['m0', 'm2', 'm4', 'm5']);
      expect(
        after.firstWhere((m) => m.body == 'm0').status,
        MessageStatus.delivered,
      );
      // Ground truth: a SECOND handle over the same store has a cold cache, so its
      // first read is a full scan. The incremental fold must agree byte-for-byte.
      final fresh = HiddenVolumeStorage(
        ({required Uint8List password, required bool create}) =>
            password.isEmpty ? null : store,
      );
      await fresh.open(password: 'pw');
      final truth = await fresh.loadMessages(a);
      expect(
        after.map((m) => '${m.body}:${m.status.index}').toList(),
        truth.map((m) => '${m.body}:${m.status.index}').toList(),
      );
    },
  );

  test('open returns false for an empty password (auth-fail path)', () async {
    final fresh = HiddenVolumeStorage(
      ({required Uint8List password, required bool create}) =>
          password.isEmpty ? null : FakeKvLogStore(),
    );
    expect(await fresh.open(password: ''), isFalse);
    expect(fresh.isOpen, isFalse);
  });

  test('node config is stored in the space and survives reopen', () async {
    expect(await storage.loadNodeConfig(), isNull);
    const toml = '[Identity]\nprivate_key = "secret"\nnode_id = "abc"\n';
    await storage.saveNodeConfig(toml);
    expect(await storage.loadNodeConfig(), toml);

    // It lives in the container, not a file — a fresh handle over the same
    // backing store still reads it (deniable, no plaintext config.toml).
    final reopened = HiddenVolumeStorage(
      ({required Uint8List password, required bool create}) => store,
    );
    await reopened.open(password: 'pw');
    expect(await reopened.loadNodeConfig(), toml);
  });

  test('the profile round-trips through the SETTINGS namespace', () async {
    await storage.saveProfile(
      const UserProfile(displayName: 'Alice', username: 'al'),
    );

    final loaded = await storage.loadProfile();
    expect(loaded, isNotNull);
    expect(loaded!.displayName, 'Alice');
    expect(loaded.username, 'al');
  });

  test('the stored record carries NO node id', () async {
    // Audit XV-06: a copy of the node id here was a second answer to "who am I"
    // that went stale on the first launch and stayed stale. The node config in
    // this same space is the only thing that can produce one.
    await storage.saveProfile(const UserProfile(displayName: 'Alice'));
    final raw = store.get(
      Ns.settings,
      Uint8List.fromList(utf8.encode('identity')),
    )!;
    final decoded = jsonDecode(utf8.decode(raw)) as Map<String, dynamic>;
    expect(decoded.keys, unorderedEquals(<String>['dn', 'u']));
  });

  test(
    'an identity record that will not parse is DAMAGED, not missing',
    () async {
      // Audit XV-13. Every unreadable shape used to come back as `null` — the
      // same answer a fresh space gives — so callers minted a random identity
      // and every "is this space empty?" guard said yes over a record that was
      // still sitting there.
      final key = Uint8List.fromList(utf8.encode('identity'));
      for (final bad in <List<int>>[
        [0xff, 0xfe, 0xfd], // not UTF-8
        utf8.encode('{"dn":'), // truncated JSON
        utf8.encode('["not","a","map"]'), // JSON, wrong shape
        utf8.encode('42'), // JSON, not an object at all
        utf8.encode('{"dn":123}'), // display name is not a string
        utf8.encode('{"u":["al"]}'), // username is not a string
      ]) {
        store.commit([PutOp(Ns.settings, key, Uint8List.fromList(bad))]);
        await expectLater(
          storage.loadProfile(),
          throwsA(isA<CorruptIdentityRecord>()),
          reason: 'blob ${utf8.decode(bad, allowMalformed: true)}',
        );
      }

      // ...and the distinction survives: with the record gone it IS missing.
      store.commit([DeleteOp(Ns.settings, key)]);
      expect(await storage.loadProfile(), isNull);
    },
  );

  test('settings round-trip', () async {
    await storage.putSetting('theme', 'dark');
    expect(await storage.getSetting('theme'), 'dark');
    expect(await storage.getSetting('missing'), isNull);
  });

  test('messages append to the log and read back in time order', () async {
    final conv = _id(1).hex;
    await storage.appendMessage(
      _msg(
        conv: conv,
        dir: MessageDirection.outgoing,
        body: 'first',
        ts: DateTime(2026, 1, 1, 10),
      ),
    );
    await storage.appendMessage(
      _msg(
        conv: conv,
        dir: MessageDirection.incoming,
        body: 'second',
        ts: DateTime(2026, 1, 1, 11),
      ),
    );

    final msgs = await storage.loadMessages(conv);
    expect(msgs.map((m) => m.body), ['first', 'second']);
    expect(msgs.last.direction, MessageDirection.incoming);

    // New profiles never consume the bounded legacy index: two messages use
    // distinct global ids inside the first deterministic shard.
    expect(store.count(Ns.messageLog), 0);
    expect(store.count(Ns.messageLogShardFirst), 2);
  });

  test(
    'concurrent appends cross a shard boundary without an active-shard race',
    () async {
      expect(
        Ns.messageLogNamespaceFor(Ns.messageLogShardCapacity),
        Ns.messageLogShardLast,
      );
      expect(
        () => Ns.messageLogNamespaceFor(Ns.messageLogShardCapacity + 1),
        throwsRangeError,
      );
      final boundaryStore = FakeKvLogStore();
      boundaryStore.commit([
        PutOp(
          Ns.settings,
          Uint8List.fromList(utf8.encode('msg_next_id')),
          Uint8List.fromList(utf8.encode('${Ns.messageLogShardSize}')),
        ),
      ]);
      final boundaryStorage = HiddenVolumeStorage(
        ({required Uint8List password, required bool create}) => boundaryStore,
      );
      await boundaryStorage.open(password: 'pw');
      final conv = _id(42).hex;
      await Future.wait([
        for (var i = 0; i < 4; i++)
          boundaryStorage.appendMessage(
            Message(
              id: 'boundary-$i',
              conversationId: conv,
              direction: MessageDirection.outgoing,
              body: 'boundary-$i',
              timestamp: DateTime(2026, 2, 1, 0, i),
              author: conv,
              seq: i + 1,
            ),
          ),
      ]);

      expect(boundaryStore.count(Ns.messageLogShardFirst), 1);
      expect(boundaryStore.count(Ns.messageLogShardFirst + 1), 3);
      expect(
        (await boundaryStorage.loadMessages(conv)).map((m) => m.id).toSet(),
        {for (var i = 0; i < 4; i++) 'boundary-$i'},
      );

      // A fresh handle discovers both shards solely from durable markers.
      final fresh = HiddenVolumeStorage(
        ({required Uint8List password, required bool create}) => boundaryStore,
      );
      await fresh.open(password: 'pw');
      expect((await fresh.loadMessages(conv)).length, 4);
    },
  );

  test('conversations are derived from the log, newest first', () async {
    final a = _id(1).hex;
    final b = _id(2).hex;
    await storage.upsertContact(Contact(nodeId: _id(2), name: 'Bob'));

    await storage.appendMessage(
      _msg(
        conv: a,
        dir: MessageDirection.outgoing,
        body: 'hi a',
        ts: DateTime(2026, 1, 1, 9),
      ),
    );
    await storage.appendMessage(
      _msg(
        conv: b,
        dir: MessageDirection.outgoing,
        body: 'hi b',
        ts: DateTime(2026, 1, 1, 12),
      ),
    );

    final convos = await storage.loadConversations();
    expect(convos.length, 2);
    // b is newer -> first; and its contact name resolved from CONTACTS.
    expect(convos.first.peer.nodeId, _id(2));
    expect(convos.first.peer.name, 'Bob');
    expect(convos.first.lastMessage?.body, 'hi b');
    // a has no stored contact -> falls back to the node id short label.
    expect(convos.last.peer.nodeId, _id(1));
  });

  test('data survives a lock/unlock cycle (same session store)', () async {
    await storage.putSetting('k', 'v');
    await storage.close();
    expect(storage.isOpen, isFalse);

    await storage.open(password: 'pw');
    expect(await storage.getSetting('k'), 'v');
  });

  test('a contact with no messages still appears in the chat list', () async {
    await storage.upsertContact(Contact(nodeId: _id(5), name: 'Carol'));

    final convos = await storage.loadConversations();
    expect(convos.map((c) => c.peer.nodeId), contains(_id(5)));
    final carol = convos.firstWhere((c) => c.peer.nodeId == _id(5));
    expect(carol.peer.name, 'Carol');
    expect(carol.lastMessage, isNull);
  });

  test('clock stand: unread follows author positions after calendar rollback', () async {
    final conv = _id(20).hex;
    final future = DateTime.utc(2036, 1, 1);
    final corrected = DateTime.utc(2026, 1, 1);
    Future<void> append(String id, int seq, DateTime ts) async {
      await storage.appendMessage(Message(
        id: id,
        conversationId: conv,
        direction: MessageDirection.incoming,
        body: id,
        timestamp: ts,
        author: conv,
        seq: seq,
      ));
    }
    Future<List<String>> unread() async =>
        (await storage.loadUnreadMessages(conv)).map((m) => m.id).toList();
    await append('before-correction', 1, future);
    await storage.markRead(conv);
    expect(await unread(), isEmpty);
    await append('after-correction', 2, corrected);
    expect(await unread(), ['after-correction']);
    expect((await storage.loadConversations()).firstWhere(
      (c) => c.id == conv,
    ).unread, 1);
    // Read it without moving the legacy calendar watermark backward.
    await storage.markRead(conv);
    expect(await unread(), isEmpty);
    expect(await storage.readMarker(conv), future.millisecondsSinceEpoch);
    await append('next-after-correction', 3, corrected);
    expect(await unread(), ['next-after-correction']);
  });

  test('portable read marks do not classify locally allocated sequences', () async {
    final conv = _id(20).hex;
    final future = DateTime.utc(2036, 1, 1);
    final corrected = DateTime.utc(2026, 1, 1);
    Future<void> append(String id, int seq, DateTime ts, bool portable) async {
      await storage.appendMessage(Message(
        id: id, conversationId: conv, direction: MessageDirection.incoming,
        body: id, timestamp: ts, author: conv, seq: seq,
        readSequencePortable: portable,
      ));
    }
    Future<Set<String>> unread() async =>
        (await storage.loadUnreadMessages(conv)).map((m) => m.id).toSet();
    await append('first', 1, future, true);
    await storage.markRead(conv);
    expect(await storage.readPositions(conv), {conv: 1});
    await append('second', 2, corrected, true);
    await append('legacy-local', 3, corrected, false);
    expect(await unread(), {'second', 'legacy-local'});
    // A legacy calendar mark must not cover new positions after rollback.
    await storage.setReadMarker(conv, future.add(const Duration(days: 1)).millisecondsSinceEpoch);
    expect(await unread(), {'second', 'legacy-local'});
    await storage.setReadPosition(conv, conv, 2);
    expect(await unread(), {'legacy-local'});
    await storage.setReadPosition(conv, conv, 1);
    expect(await storage.readPositions(conv), {conv: 2});
    expect(await unread(), {'legacy-local'});
    await storage.markRead(conv);
    expect(await unread(), isEmpty);
    expect(await storage.readPositions(conv), {conv: 2});
    await storage.close();
    await storage.open(password: 'pw', createIfMissing: false);
    expect(await storage.readPositions(conv), {conv: 2});
    expect(await unread(), isEmpty);
    await append('new-wire', 4, corrected, true);
    expect(await unread(), {'new-wire'});
  });

  test('unread counts incoming messages; markRead resets it', () async {
    final conv = _id(20).hex;
    await storage.appendMessage(
      _msg(
        conv: conv,
        dir: MessageDirection.incoming,
        body: 'one',
        ts: DateTime(2026, 5, 1, 10),
      ),
    );
    await storage.appendMessage(
      _msg(
        conv: conv,
        dir: MessageDirection.incoming,
        body: 'two',
        ts: DateTime(2026, 5, 1, 11),
      ),
    );
    // Our own outgoing message never counts as unread.
    await storage.appendMessage(
      _msg(
        conv: conv,
        dir: MessageDirection.outgoing,
        body: 'mine',
        ts: DateTime(2026, 5, 1, 12),
      ),
    );

    expect(
      (await storage.loadConversations())
          .firstWhere((c) => c.id == conv)
          .unread,
      2,
    );

    // Opening it marks read up to the latest message.
    await storage.markRead(conv);
    expect(
      (await storage.loadConversations())
          .firstWhere((c) => c.id == conv)
          .unread,
      0,
    );

    // A newer incoming bumps unread again.
    await storage.appendMessage(
      _msg(
        conv: conv,
        dir: MessageDirection.incoming,
        body: 'three',
        ts: DateTime(2026, 5, 1, 13),
      ),
    );
    expect(
      (await storage.loadConversations())
          .firstWhere((c) => c.id == conv)
          .unread,
      1,
    );
  });

  test(
    'loadRoster is null for a plain identity space (the discriminator)',
    () async {
      expect(await storage.loadRoster(), isNull);
    },
  );

  test('an unreadable roster is never silently rewritten', () async {
    // loadRoster answers null for BOTH "no roster" and "a roster I could not
    // parse", and _updateRoster starts from an empty list on null. Without a
    // guard, adding one identity to a master whose roster blob is damaged
    // rewrites it with that single entry — and the SpaceKeys of every other
    // identity, which exist nowhere else, are gone. The child spaces stay on
    // disk and can never be opened again.
    await storage.saveRoster([
      RosterEntry(label: 'me', spaceKeys: Uint8List.fromList(List.filled(64, 1))),
      RosterEntry(
        label: 'work',
        spaceKeys: Uint8List.fromList(List.filled(64, 2)),
      ),
    ]);
    // Damage it underneath the storage layer, the way a truncated write or a
    // format regression would.
    store.commit([
      PutOp(
        Ns.settings,
        Uint8List.fromList(utf8.encode('master:roster')),
        Uint8List.fromList(utf8.encode('{not json at all')),
      ),
    ]);
    expect(
      await storage.loadRoster(),
      isNull,
      reason: 'readers still degrade rather than wedge the master open',
    );

    await expectLater(
      storage.saveRoster([
        RosterEntry(
          label: 'newcomer',
          spaceKeys: Uint8List.fromList(List.filled(64, 3)),
        ),
      ]),
      throwsA(isA<StateError>()),
    );
  });

  test(
    'roster round-trips: labels + opaque SpaceKeys, survives reopen',
    () async {
      final entries = [
        RosterEntry(
          label: 'me',
          spaceKeys: Uint8List.fromList(List.filled(64, 1)),
        ),
        RosterEntry(
          label: 'relatives',
          spaceKeys: Uint8List.fromList(List.filled(64, 2)),
          anonymous: true,
        ),
      ];
      await storage.saveRoster(entries);

      final back = await storage.loadRoster();
      expect(back, isNotNull);
      expect(back!.map((e) => e.label), ['me', 'relatives']);
      expect(back[0].spaceKeys, entries[0].spaceKeys);
      expect(back[1].spaceKeys, entries[1].spaceKeys);
      // The per-identity anonymous-routing flag round-trips.
      expect(back[0].anonymous, isFalse);
      expect(back[1].anonymous, isTrue);

      // A fresh handle over the same backing store still reads it (lives in the
      // container, no on-disk index).
      final reopened = HiddenVolumeStorage(
        ({required Uint8List password, required bool create}) => store,
      );
      await reopened.open(password: 'pw');
      expect((await reopened.loadRoster())!.map((e) => e.label), [
        'me',
        'relatives',
      ]);
    },
  );

  test('a messaged contact sorts above a message-less one', () async {
    await storage.upsertContact(Contact(nodeId: _id(5), name: 'Carol'));
    await storage.appendMessage(
      _msg(
        conv: _id(6).hex,
        dir: MessageDirection.outgoing,
        body: 'yo',
        ts: DateTime(2026, 2, 1),
      ),
    );

    final convos = await storage.loadConversations();
    expect(convos.first.peer.nodeId, _id(6)); // has a message
    expect(convos.last.peer.nodeId, _id(5)); // message-less, at the bottom
  });

  test('editMessage replaces the body in place and marks it edited', () async {
    final conv = _id(7).hex;
    final m = _msg(
      conv: conv,
      dir: MessageDirection.outgoing,
      body: 'origial',
      ts: DateTime(2026, 3, 1),
    );
    await storage.appendMessage(m);

    await storage.editMessage(conv, m.id, 'corrected');

    final msgs = await storage.loadMessages(conv);
    expect(msgs.length, 1); // no duplicate row — last-write-wins by log_id
    expect(msgs.single.body, 'corrected');
    expect(msgs.single.edited, isTrue);
    // The prior text no longer reads back anywhere in the log.
    expect(msgs.any((x) => x.body == 'origial'), isFalse);
  });

  test(
    'deleteMessage removes it entirely (incl. a received message)',
    () async {
      final conv = _id(8).hex;
      final incoming = _msg(
        conv: conv,
        dir: MessageDirection.incoming,
        body: 'received secret',
        ts: DateTime(2026, 3, 2),
      );
      final mine = _msg(
        conv: conv,
        dir: MessageDirection.outgoing,
        body: 'keep me',
        ts: DateTime(2026, 3, 3),
      );
      await storage.appendMessage(incoming);
      await storage.appendMessage(mine);

      await storage.deleteMessage(conv, incoming.id);

      final msgs = await storage.loadMessages(conv);
      expect(msgs.map((m) => m.body), ['keep me']);
      expect(msgs.any((m) => m.body == 'received secret'), isFalse);
    },
  );

  test('edit/delete on an unknown id is a no-op', () async {
    await storage.editMessage(_id(9).hex, 'nope', 'x');
    await storage.deleteMessage(_id(9).hex, 'nope');
    expect(await storage.loadMessages(_id(9).hex), isEmpty);
  });

  test('deleting a file message also purges the stored blob', () async {
    final conv = _id(11).hex;
    await storage.storeFile(
      'blob1',
      Uint8List.fromList([1, 2, 3, 4]),
      name: 'secret.bin',
    );
    await storage.storeFile(
      'mf:blob1',
      Uint8List.fromList([9, 9]),
      name: 'manifest',
    );
    final m = Message(
      id: 'filemsg',
      conversationId: conv,
      direction: MessageDirection.incoming,
      body: '📎 secret.bin',
      timestamp: DateTime(2026, 3, 5),
      fileId: 'blob1',
      fileName: 'secret.bin',
    );
    await storage.appendMessage(m);
    expect(await storage.loadFile('blob1'), isNotNull);

    await storage.deleteMessage(conv, 'filemsg');
    await storage.scrubDeleted();

    expect(await storage.loadMessages(conv), isEmpty);
    expect(await storage.loadFile('blob1'), isNull); // blob gone, not just row
    expect(await storage.loadFile('mf:blob1'), isNull);
  });

  test(
    'a deduplicated blob survives until its last chat reference is deleted',
    () async {
      final firstConv = _id(12).hex;
      final secondConv = _id(13).hex;
      await storage.storeFile(
        'shared-blob',
        Uint8List.fromList([5, 4, 3, 2, 1]),
        name: 'shared.bin',
      );
      for (final entry in [(firstConv, 'first'), (secondConv, 'second')]) {
        await storage.appendMessage(
          Message(
            id: entry.$2,
            conversationId: entry.$1,
            direction: MessageDirection.outgoing,
            body: '📎 shared.bin',
            timestamp: DateTime(2026, 3, 5),
            fileId: 'shared-blob',
            fileName: 'shared.bin',
          ),
        );
      }

      await storage.deleteMessage(firstConv, 'first');
      expect(await storage.hasFile('shared-blob'), isTrue);

      await storage.deleteMessage(secondConv, 'second');
      expect(await storage.hasFile('shared-blob'), isFalse);
    },
  );

  test(
    'clearing one chat retains content referenced by another chat',
    () async {
      final first = _id(14);
      final second = _id(15);
      await storage.storeFile(
        'clear-shared',
        Uint8List.fromList([1, 3, 5, 7]),
        name: 'shared.bin',
      );
      for (final entry in [(first, 'clear-first'), (second, 'clear-second')]) {
        await storage.appendMessage(
          Message(
            id: entry.$2,
            conversationId: entry.$1.hex,
            direction: MessageDirection.outgoing,
            body: '📎 shared.bin',
            timestamp: DateTime(2026, 3, 5),
            fileId: 'clear-shared',
            fileName: 'shared.bin',
          ),
        );
      }

      await storage.clearMessages(first);
      expect(await storage.hasFile('clear-shared'), isTrue);

      await storage.clearMessages(second);
      expect(await storage.hasFile('clear-shared'), isFalse);
    },
  );

  test(
    'retention pruning keeps a blob referenced outside the pruned chat',
    () async {
      final oldPeer = _id(17);
      final livePeer = _id(18);
      await storage.storeFile(
        'prune-shared',
        Uint8List.fromList([8, 6, 4, 2]),
        name: 'shared.bin',
      );
      await storage.appendMessage(
        Message(
          id: 'prune-old',
          conversationId: oldPeer.hex,
          direction: MessageDirection.outgoing,
          body: '📎 shared.bin',
          timestamp: DateTime(2020),
          fileId: 'prune-shared',
          fileName: 'shared.bin',
        ),
      );
      await storage.appendMessage(
        Message(
          id: 'prune-live',
          conversationId: livePeer.hex,
          direction: MessageDirection.outgoing,
          body: '📎 shared.bin',
          timestamp: DateTime.now(),
          fileId: 'prune-shared',
          fileName: 'shared.bin',
        ),
      );

      expect(await storage.pruneConversation(oldPeer, 30), 1);
      expect(await storage.hasFile('prune-shared'), isTrue);

      await storage.deleteMessage(livePeer.hex, 'prune-live');
      expect(await storage.hasFile('prune-shared'), isFalse);
    },
  );

  test(
    'deleting a chat post retains content owned by the cloud index',
    () async {
      final conv = _id(16).hex;
      final cid = List.filled(64, 'b').join();
      final bytes = Uint8List.fromList([2, 4, 6, 8]);
      await storage.storeFile(cid, bytes, name: 'cloud-shared.bin');
      final item = CloudItem(
        id: 'cloud_chat_owner',
        kind: CloudItemKind.file,
        name: 'cloud-shared.bin',
        contentId: cid,
        size: bytes.length,
        createdAtMs: 1,
        modifiedAtMs: 1,
        revision: 1,
        deleted: false,
      );
      await storage.putSetting(
        'cloud.index.v1',
        jsonEncode([item.toEvent().toBody()]),
      );
      await storage.appendMessage(
        Message(
          id: 'cloud-share-post',
          conversationId: conv,
          direction: MessageDirection.outgoing,
          body: '📎 cloud-shared.bin',
          timestamp: DateTime(2026, 3, 5),
          fileId: cid,
          fileName: 'cloud-shared.bin',
        ),
      );

      await storage.deleteMessage(conv, 'cloud-share-post');

      expect(await storage.loadFile(cid), bytes);
    },
  );

  test(
    'settings GC retains blobs referenced only by the cloud index',
    () async {
      final cid = List.filled(64, 'a').join();
      final bytes = Uint8List.fromList([1, 2, 3, 4]);
      await storage.storeFile(cid, bytes, name: 'cloud.bin');
      await storage.storeFile('mf:$cid', bytes, name: 'cloud-manifest');
      final item = CloudItem(
        id: 'cloud_gc',
        kind: CloudItemKind.file,
        name: 'cloud.bin',
        contentId: cid,
        size: bytes.length,
        createdAtMs: 1,
        modifiedAtMs: 1,
        revision: 1,
        deleted: false,
      );
      await storage.putSetting(
        'cloud.index.v1',
        jsonEncode([item.toEvent().toBody()]),
      );

      await storage.sweepSettingsGarbage();

      expect(await storage.loadFile(cid), bytes);
      expect(await storage.loadFile('mf:$cid'), bytes);
    },
  );

  test('settings GC retains every unresolved cloud note head', () async {
    final rootCid = List.filled(64, 'a').join();
    final leftCid = List.filled(64, 'c').join();
    final rightCid = List.filled(64, 'd').join();
    final leftBytes = Uint8List.fromList([1, 3, 5]);
    final rightBytes = Uint8List.fromList([2, 4, 6]);
    await storage.storeFile(leftCid, leftBytes, name: 'left-note');
    await storage.storeFile(rightCid, rightBytes, name: 'right-note');
    await storage.storeFile('mf:$leftCid', leftBytes, name: 'cloud-manifest');
    await storage.storeFile('mf:$rightCid', rightBytes, name: 'cloud-manifest');
    CloudItem branch(String cid, int modified) => CloudItem(
      id: 'cloud_note_branches',
      kind: CloudItemKind.note,
      name: 'Branched note',
      contentId: cid,
      size: 3,
      createdAtMs: 1,
      modifiedAtMs: modified,
      revision: 2,
      deleted: false,
      parentContentIds: [rootCid],
    );
    await storage.putSetting(
      'cloud.index.v1',
      jsonEncode([
        branch(leftCid, 2).toEvent().toBody(),
        branch(rightCid, 3).toEvent().toBody(),
      ]),
    );

    await storage.sweepSettingsGarbage();

    expect(await storage.loadFile(leftCid), leftBytes);
    expect(await storage.loadFile(rightCid), rightBytes);
    expect(await storage.loadFile('mf:$leftCid'), leftBytes);
    expect(await storage.loadFile('mf:$rightCid'), rightBytes);
  });

  test(
    'settings GC reads the chunked cloud index beyond one setting record',
    () async {
      final liveCid = List.filled(64, 'e').join();
      final liveBytes = Uint8List.fromList([9, 8, 7, 6]);
      await storage.storeFile(liveCid, liveBytes, name: 'chunked-cloud.bin');
      await storage.storeFile('mf:$liveCid', liveBytes, name: 'cloud-manifest');
      final rows = <String>[];
      for (var index = 0; index < 80; index++) {
        final cid = index == 79
            ? liveCid
            : index.toRadixString(16).padLeft(64, '0');
        rows.add(
          CloudItem(
            id: 'chunked_cloud_$index',
            kind: CloudItemKind.file,
            name: 'item-$index.bin',
            contentId: cid,
            size: 4,
            createdAtMs: index + 1,
            modifiedAtMs: index + 1,
            revision: 1,
            deleted: false,
          ).toEvent().toBody(),
        );
      }
      final encoded = Uint8List.fromList(utf8.encode(jsonEncode(rows)));
      expect(encoded.length, greaterThan(4096));
      await storage.storeFile(
        'cloud.index.v1.a',
        encoded,
        name: 'cloud-materialized-index',
      );
      await storage.putSetting('cloud.index.v1.active', 'corrupt-pointer');

      await storage.sweepSettingsGarbage();

      expect(await storage.loadFile(liveCid), liveBytes);
      expect(await storage.loadFile('mf:$liveCid'), liveBytes);
    },
  );

  test(
    'concurrent file stores do not collide (serialized log-id allocation)',
    () async {
      // Sending a file while an inbound one completes drives two storeFile calls at
      // once. Each reads file_next_log, appends its chunks across several commits,
      // then bumps the counter LAST — without the file gate they would read the
      // same base and write colliding chunk log-ids, corrupting both blobs. Fire
      // several multi-chunk stores at once and assert every blob round-trips.
      final blobs = {
        for (var i = 0; i < 6; i++)
          'f$i': Uint8List.fromList(
            List.generate(20000, (j) => (i * 97 + j) % 256),
          ),
      };
      await Future.wait([
        for (final e in blobs.entries) storage.storeFile(e.key, e.value),
      ]);
      for (final e in blobs.entries) {
        expect(
          await storage.loadFile(e.key),
          e.value,
          reason: '${e.key} survived concurrent stores intact',
        );
      }
    },
  );

  test('editing a delivered message preserves its delivery status', () async {
    final conv = _id(12).hex;
    final m = _msg(
      conv: conv,
      dir: MessageDirection.outgoing,
      body: 'v1',
      ts: DateTime(2026, 4, 1),
    );
    await storage.appendMessage(m);
    await storage.markMessageStatus(conv, m.id, MessageStatus.delivered);

    await storage.editMessage(conv, m.id, 'v2');

    final msg = (await storage.loadMessages(conv)).single;
    expect(msg.body, 'v2');
    expect(msg.edited, isTrue);
    expect(
      msg.status,
      MessageStatus.delivered,
      reason: 'an edit must not reset delivery state',
    );
  });

  test(
    'a status update after an edit still folds onto the edited message',
    () async {
      final conv = _id(13).hex;
      final m = _msg(
        conv: conv,
        dir: MessageDirection.outgoing,
        body: 'hello',
        ts: DateTime(2026, 4, 2),
      );
      await storage.appendMessage(m);
      await storage.editMessage(conv, m.id, 'hello (fixed)');
      await storage.markMessageStatus(conv, m.id, MessageStatus.delivered);

      final msg = (await storage.loadMessages(conv)).single;
      expect(msg.body, 'hello (fixed)');
      expect(msg.edited, isTrue);
      expect(msg.status, MessageStatus.delivered);
    },
  );

  test('a fold-warming lookup (isMessageDeleted) does not stale-cache '
      'loadMessages (scan-throughput cache invariant)', () async {
    final conv = _id(33).hex;
    // isMessageDeleted / a dedup check runs the shared incremental fold; a later
    // loadMessages must observe the SAME up-to-date state, not a stale list cached
    // before the message was folded in.
    expect(
      await storage.isMessageDeleted(conv, 'x'),
      isFalse,
    ); // warms an empty fold
    expect(await storage.loadMessages(conv), isEmpty);
    await storage.appendMessage(
      _msg(
        conv: conv,
        dir: MessageDirection.incoming,
        body: 'arrived',
        ts: DateTime(2026, 7, 1),
      ),
    );
    // Warm the fold via the lookup FIRST (advances the fold watermark)...
    expect(await storage.isMessageDeleted(conv, 'x'), isFalse);
    // ...then loadMessages must still see the new message (not a stale cache).
    expect((await storage.loadMessages(conv)).map((m) => m.body), ['arrived']);
  });

  test('two conversations with the SAME message id both survive the scan '
      '(MSGID-GLOBAL scan-collision)', () async {
    final convA = _id(40).hex;
    final convB = _id(41).hex;
    // A hostile peer in B reuses an id that also names a message in A. Keying the
    // scan by the bare id would let B's message overwrite A's in the fold.
    await storage.appendMessage(
      Message(
        id: 'dup',
        conversationId: convA,
        direction: MessageDirection.incoming,
        body: 'A original',
        timestamp: DateTime(2026, 6, 1),
      ),
    );
    await storage.appendMessage(
      Message(
        id: 'dup',
        conversationId: convB,
        direction: MessageDirection.incoming,
        body: 'B impostor',
        timestamp: DateTime(2026, 6, 2),
      ),
    );

    final inA = await storage.loadMessages(convA);
    final inB = await storage.loadMessages(convB);
    expect(
      inA.map((m) => m.body),
      ['A original'],
      reason: "A's message must not be erased by B's same-id message",
    );
    expect(inB.map((m) => m.body), ['B impostor']);

    // Deleting B's copy leaves A's intact (delete is conversation-scoped).
    await storage.deleteMessage(convB, 'dup');
    expect((await storage.loadMessages(convA)).map((m) => m.body), [
      'A original',
    ]);
    expect(await storage.loadMessages(convB), isEmpty);
  });

  test('a status op is conversation-scoped: a foreign conversation cannot flip '
      'another chat\'s message status', () async {
    final convA = _id(30).hex;
    final convB = _id(31).hex;
    final m = Message(
      id: 'shared-status-id',
      conversationId: convA,
      direction: MessageDirection.outgoing,
      body: 'to A',
      timestamp: DateTime(2026, 5, 2),
      status: MessageStatus.sent,
    );
    await storage.appendMessage(m);
    // An attacker in conversation B names A's id. The op must NOT apply.
    await storage.markMessageStatus(
      convB,
      'shared-status-id',
      MessageStatus.delivered,
    );
    expect(
      (await storage.loadMessages(convA)).single.status,
      MessageStatus.sent,
      reason: 'a status from another conversation must not apply',
    );
    // The owning conversation CAN flip it.
    await storage.markMessageStatus(
      convA,
      'shared-status-id',
      MessageStatus.delivered,
    );
    expect(
      (await storage.loadMessages(convA)).single.status,
      MessageStatus.delivered,
    );
  });

  test('deleting the same message twice is idempotent', () async {
    final conv = _id(14).hex;
    final m = _msg(
      conv: conv,
      dir: MessageDirection.incoming,
      body: 'gone',
      ts: DateTime(2026, 4, 3),
    );
    await storage.appendMessage(m);

    await storage.deleteMessage(conv, m.id);
    await storage.deleteMessage(conv, m.id); // already tombstoned → no-op

    expect(await storage.loadMessages(conv), isEmpty);
  });

  test('editing a deleted message is a no-op (cannot resurrect)', () async {
    final conv = _id(15).hex;
    final m = _msg(
      conv: conv,
      dir: MessageDirection.outgoing,
      body: 'secret',
      ts: DateTime(2026, 4, 4),
    );
    await storage.appendMessage(m);
    await storage.deleteMessage(conv, m.id);

    await storage.editMessage(conv, m.id, 'resurrected?');

    expect(await storage.loadMessages(conv), isEmpty);
  });

  test('a deleted id stays gone after a scrub pass', () async {
    final conv = _id(10).hex;
    final m = _msg(
      conv: conv,
      dir: MessageDirection.outgoing,
      body: 'burn after reading',
      ts: DateTime(2026, 3, 4),
    );
    await storage.appendMessage(m);
    await storage.deleteMessage(conv, m.id);
    await storage.scrubDeleted(); // reclaim orphaned chunks

    expect(await storage.loadMessages(conv), isEmpty);
  });

  test('edit/delete are conversation-scoped: naming a foreign conversation '
      'cannot touch another chat\'s message (MSGID-GLOBAL)', () async {
    // Victim's message lives in conversation A. An attacker controls a DIFFERENT
    // conversation B and (somehow) learns the victim message's id — historically
    // the index keyed on the bare id, so a del/edit driven by B's wire envelope
    // rewrote A's message. With per-conversation scoping, B naming A's id is a
    // pure no-op against A.
    final convA = _id(20).hex;
    final convB = _id(21).hex;
    final victim = Message(
      id: 'shared-id',
      conversationId: convA,
      direction: MessageDirection.incoming,
      body: 'private to A',
      timestamp: DateTime(2026, 5, 1),
    );
    await storage.appendMessage(victim);

    // Attacker in conversation B tries to erase / rewrite A's id.
    await storage.deleteMessage(convB, 'shared-id');
    await storage.editMessage(convB, 'shared-id', 'tampered by B');
    expect(
      await storage.isMessageDeleted(convB, 'shared-id'),
      isFalse,
      reason: 'B must not see A\'s message as deleted',
    );

    // A's message is untouched.
    final inA = (await storage.loadMessages(convA)).single;
    expect(inA.body, 'private to A');
    expect(inA.edited, isFalse);

    // The legitimate owner (conversation A) CAN delete it.
    await storage.deleteMessage(convA, 'shared-id');
    expect(await storage.loadMessages(convA), isEmpty);
    expect(await storage.isMessageDeleted(convA, 'shared-id'), isTrue);
  });

  // Event-log gap detection (doc/EVENT-LOG-IMPL-PLAN.md "Sync + gap-fill",
  // step 3b): conversationSync derives, per author, the contiguous high-water
  // (the ack) and the named holes (re-request ranges) from the durable
  // (author, seq) the log rows carry. Posts, edits, voids, and delete
  // tombstones each consume a seq, so all must keep their slot for the
  // high-water to advance (R4).
  group('conversationSync (event-log high-water + holes)', () {
    final conv = _id(7).hex;
    final authorA = _id(20).hex;
    final authorB = _id(21).hex;

    // A wire-delivered event keeps the SENDER's (author, seq) verbatim — storage
    // stores them as-is and does NOT bump its local counter. This mirrors how the
    // fold lands an incoming event under the sender's seq, letting us script an
    // exact per-author seq set.
    Message ev(String author, int seq) => Message(
      id: '$author#$seq',
      conversationId: conv,
      direction: MessageDirection.incoming,
      body: 'm$seq',
      timestamp: DateTime(2026, 6, seq.clamp(1, 28)),
      author: author,
      seq: seq,
    );

    Message outgoing(String id, DateTime ts) => Message(
      id: id,
      conversationId: conv,
      direction: MessageDirection.outgoing,
      body: id,
      timestamp: ts,
    );

    test(
      'a gap-free stream reports the full high-water and no holes',
      () async {
        for (final s in [1, 2, 3]) {
          await storage.appendMessage(ev(authorA, s));
        }
        final sync = await storage.conversationSync(conv);
        expect(sync.highWater[authorA], 3);
        expect(sync.holes[authorA], isNull);
      },
    );

    test('an interior gap stalls high-water and is named as a hole', () async {
      for (final s in [1, 2, 4]) {
        await storage.appendMessage(ev(authorA, s));
      }
      final sync = await storage.conversationSync(conv);
      expect(sync.highWater[authorA], 2, reason: 'stalls before the missing 3');
      expect(sync.holes[authorA], [(3, 3)]);
    });

    test('a missing seq 1 yields high-water 0 (reconcile-from-zero)', () async {
      for (final s in [2, 3]) {
        await storage.appendMessage(ev(authorA, s));
      }
      final sync = await storage.conversationSync(conv);
      expect(sync.highWater[authorA], 0);
      expect(sync.holes[authorA], [(1, 1)]);
    });

    test('a multi-seq gap coalesces into one [lo, hi] range', () async {
      for (final s in [1, 5]) {
        await storage.appendMessage(ev(authorA, s));
      }
      final sync = await storage.conversationSync(conv);
      expect(sync.highWater[authorA], 1);
      expect(sync.holes[authorA], [(2, 4)]);
    });

    test('multiple gaps surface as separate ranges', () async {
      for (final s in [1, 3, 6]) {
        await storage.appendMessage(ev(authorA, s));
      }
      final sync = await storage.conversationSync(conv);
      expect(sync.highWater[authorA], 1);
      expect(sync.holes[authorA], [(2, 2), (4, 5)]);
    });

    test('two authors keep independent high-water streams', () async {
      await storage.appendMessage(ev(authorA, 1));
      await storage.appendMessage(ev(authorA, 2));
      await storage.appendMessage(ev(authorB, 1));
      await storage.appendMessage(ev(authorB, 3));
      final sync = await storage.conversationSync(conv);
      expect(sync.highWater[authorA], 2);
      expect(sync.holes[authorA], isNull);
      expect(sync.highWater[authorB], 1);
      expect(sync.holes[authorB], [(2, 2)]);
    });

    test('an empty/unknown conversation yields empty maps', () async {
      final sync = await storage.conversationSync(_id(99).hex);
      expect(sync.highWater, isEmpty);
      expect(sync.holes, isEmpty);
    });

    test(
      'a locally-allocated post + its edit both advance the high-water',
      () async {
        // author=null → storage allocates author=conv, seq 1 (post) then 2 (edit).
        final post = await storage.appendMessage(
          outgoing('p1', DateTime(2026, 6, 1)),
        );
        expect(post.seq, 1);
        await storage.editMessage(conv, 'p1', 'hi (edited)');
        final sync = await storage.conversationSync(conv);
        expect(sync.highWater[conv], 2, reason: 'post seq 1 + edit seq 2');
        expect(sync.holes[conv], isNull);
      },
    );

    test(
      'a deleted message KEEPS its seq slot so high-water does not stall (R4)',
      () async {
        final stored = [
          for (var i = 0; i < 3; i++)
            await storage.appendMessage(
              outgoing('d$i', DateTime(2026, 6, i + 1)),
            ),
        ];
        expect(
          (await storage.conversationSync(conv)).highWater[conv],
          3,
          reason: 'sanity: gap-free 1..3',
        );
        // Delete the MIDDLE message (seq 2): without the R4 slot-preservation its
        // seq would vanish and high-water would regress to 1 with a hole at 2.
        final middle = stored.firstWhere((m) => m.seq == 2);
        await storage.deleteMessage(conv, middle.id);
        final sync = await storage.conversationSync(conv);
        expect(
          sync.highWater[conv],
          3,
          reason:
              'the tombstone keeps the seq slot — high-water must not regress',
        );
        expect(sync.holes[conv], isNull);
      },
    );

    // The hole derivation must cost what the LOG holds, not what a seq NAMES.
    // An accepted peer picks the seq: one ~60-byte void frame (an inert slot —
    // no visible message, nothing to notice or delete) named a number, and the
    // derivation used to count every integer up to it on the UI isolate. At the
    // 64-bit maximum the counter overflowed to the minimum negative and the
    // condition was true again, so it never returned — and the fold re-runs on
    // every start, so the app never recovered.
    test(
      'holes are derived from the seqs held, so a huge seq costs no more than '
      'a small one — and a 64-bit one still returns',
      () async {
        for (final s in [1, 2, 3]) {
          await storage.appendMessage(ev(authorA, s));
        }
        // Deliberately out of order, and adjacent to each other, so the walk
        // must SORT and must not invent a range between neighbours.
        await storage.applyRemoteVoid(conv, authorA, 2000000001);
        await storage.applyRemoteVoid(conv, authorA, 2000000000);

        final startedAt = DateTime.now();
        final sync = await storage.conversationSync(conv);
        final elapsed = DateTime.now().difference(startedAt);
        expect(sync.highWater[authorA], 3);
        expect(
          sync.holes[authorA],
          [(4, 1999999999)],
          reason: 'one span between seq 3 and the pair, and none between the '
              'two adjacent slots',
        );
        // A BUDGET, not "it eventually finished": counting hw+1…2e9 for this
        // exact input took tens of seconds, walking the five stored seqs takes
        // microseconds. This must fail BEFORE the 64-bit case below, which a
        // counting form would never return from at all.
        expect(
          elapsed.inMilliseconds,
          lessThan(3000),
          reason: 'cost must track the 5 stored seqs, not the value 2e9',
        );

        // The same shape at the 64-bit maximum — the value that used to hang
        // for good. Reached only once the budget above has held.
        const intMax = 9223372036854775807;
        await storage.applyRemoteVoid(conv, authorA, intMax);
        final poisoned = await storage.conversationSync(conv);
        expect(poisoned.highWater[authorA], 3);
        expect(poisoned.holes[authorA], [
          (4, 1999999999),
          (2000000002, intMax - 1),
        ]);
      },
    );

    test(
      'deleting an EDITED message keeps both the post and edit seq slots',
      () async {
        final post = await storage.appendMessage(
          outgoing('e1', DateTime(2026, 6, 1)),
        );
        expect(post.seq, 1);
        await storage.editMessage(conv, 'e1', 'edited'); // consumes seq 2
        // A later post at seq 3 so a dropped edit seq would show as an interior
        // hole (2), not merely a shorter tail.
        final later = await storage.appendMessage(
          outgoing('e2', DateTime(2026, 6, 3)),
        );
        expect(later.seq, 3);
        await storage.deleteMessage(
          conv,
          'e1',
        ); // tombstones post (1), voids edit (2)
        final sync = await storage.conversationSync(conv);
        expect(
          sync.highWater[conv],
          3,
          reason:
              'post (1, tombstone) + edit (2, void) + post (3) all retained',
        );
        expect(sync.holes[conv], isNull);
      },
    );
  });

  group('on-disk tier is a property of the file, not of the current call', () {
    late Directory blobRoot;

    setUp(() async {
      blobRoot = await Directory.systemTemp.createTemp('xveil-hv-tier-test');
      storage.useOnDiskTier(blobRoot, minBytes: 64);
    });
    tearDown(() async {
      if (await blobRoot.exists()) await blobRoot.delete(recursive: true);
    });

    test('one metadata lookup selects and writes each on-disk piece', () async {
      final counted = _CountingBlobMetaStore();
      final target = HiddenVolumeStorage(
        ({required Uint8List password, required bool create}) => counted,
      );
      await target.open(password: 'pw', createIfMissing: true);
      addTearDown(target.close);
      target.useOnDiskTier(blobRoot, minBytes: 1);
      final data = Uint8List.fromList(List.generate(150, (i) => i));
      for (var index = 0; index < 2; index++) {
        final before = counted.blobMetaReads;
        await target.storeFilePiece(
          'lookup-count',
          index,
          2,
          100,
          150,
          Uint8List.sublistView(data, index * 100, index == 0 ? 100 : 150),
        );
        expect(counted.blobMetaReads - before, 1);
      }
      expect(await target.hasFile('lookup-count'), isTrue);
      expect(await target.readFileRange('lookup-count', 0, 150), data);
    });
    test('a smaller-looking restore cannot move a blob into the volume',
        () async {
      const ps = 100, pc = 3, sz = 250;
      await storage.storeFilePiece('cid-tier', 0, pc, ps, sz, Uint8List(ps));
      await storage.storeFilePiece('cid-tier', 1, pc, ps, sz, Uint8List(ps));
      await storage.storeFilePiece('cid-tier', 2, pc, ps, sz, Uint8List(50));
      expect(await storage.hasFile('cid-tier'), isTrue);

      // Routing used to be re-decided per call from totalSize alone, so this
      // one — under the 64-byte threshold — landed in the in-volume store while
      // the pieces above stayed on disk. One content id, two tiers, each half
      // answering hasFile about its own half.
      await expectLater(
        storage.storeFilePiece('cid-tier', 0, 1, 50, 50, Uint8List(50)),
        throwsA(isA<StateError>()),
      );
      expect(await storage.hasFile('cid-tier'), isTrue,
          reason: 'the refused restore must leave the blob as it was');
    });

    test('a piece outside the recorded layout is refused', () async {
      const ps = 100, pc = 2, sz = 150;
      await storage.storeFilePiece('cid-idx', 0, pc, ps, sz, Uint8List(ps));
      await expectLater(
        storage.storeFilePiece('cid-idx', 7, pc, ps, sz, Uint8List(ps)),
        throwsA(isA<RangeError>()),
      );
      await expectLater(
        storage.storeFilePiece('cid-idx', 1, pc, ps, sz, Uint8List(ps)),
        throwsA(isA<StateError>()),
        reason: 'the last piece carries the remainder, not a full pieceSize',
      );
    });
  });

  // A conversation whose contact row was NEVER WRITTEN came back as an
  // ACCEPTED contact: `Contact`'s own default status is `accepted`, and the
  // missing-row branch of `_contactFor` built one of those.
  //
  // Measured live on a two-device stand (2026-09-20). The second device of one
  // identity mirrors the outgoing GREETING of a contact request but
  // deliberately does not mirror a pending status (`applyMirroredContactStatus`
  // refuses a mirrored pending), so it held two chats with no contact rows —
  // and listed BOTH as accepted, `canMessage: true`. One of them had never
  // received the request at all (its deposit was still in backoff): it had
  // never seen a request, let alone answered one, and the second device offered
  // to message it.
  //
  // Not cosmetic. `canMessage`, the realtime-control gate, content publish and
  // group recommendations all key on `status == accepted`, and
  // `capPreConsentIntros` returns early for an accepted peer — so the
  // pre-consent intro cap stopped applying to a peer who had consented to
  // nothing.
  test('a conversation with no contact row is not consent', () async {
    // Exactly the sibling's state: a mirrored outgoing greeting, no row.
    await storage.appendMessage(
      _msg(
        conv: _id(7).hex,
        dir: MessageDirection.outgoing,
        body: 'hello',
        ts: DateTime(2026, 9, 20),
      ),
    );
    expect(
      await storage.getContact(_id(7)),
      isNull,
      reason: 'the fixture is wrong: this test needs a row that does not exist',
    );

    final convs = await storage.loadConversations();
    final synthesised = convs.firstWhere((c) => c.peer.nodeId == _id(7));
    expect(
      synthesised.peer.status,
      isNot(ContactStatus.accepted),
      reason: 'a row nobody ever wrote was read back as consent',
    );
    expect(synthesised.peer.canMessage, isFalse);

    // CONTROL: a row that WAS written as accepted still reads as accepted, so
    // this cannot be satisfied by refusing everyone.
    await storage.upsertContact(Contact(nodeId: _id(8)));
    final stored = (await storage.loadConversations())
        .firstWhere((c) => c.peer.nodeId == _id(8));
    expect(stored.peer.status, ContactStatus.accepted);
    expect(stored.peer.canMessage, isTrue);
  });
}
