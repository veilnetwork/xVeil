import 'dart:async';
import 'dart:convert';

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fake_async/fake_async.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/domain/call_log.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/device_history_ask.dart';
import 'package:xveil/domain/device_sync.dart';
import 'package:xveil/domain/inline_custom_emoji.dart';
import 'package:xveil/domain/media_object.dart';
import 'package:xveil/state/device_history_backfill.dart';

NodeId _id(int seed) => NodeId(Uint8List.fromList(List.filled(32, seed)));

HiddenVolumeStorage _storage() {
  final store = FakeKvLogStore();
  return HiddenVolumeStorage(
    ({required password, required bool create}) => store,
  );
}

// The pacing tests use values read from the real fake-HV fixture, but create
// every Future in the fake-clock zone. An already-open storage gate belongs to
// the parent zone and cannot be advanced by FakeAsync.flushMicrotasks.
class _HistorySnapshot implements Storage {
  _HistorySnapshot(this.conversations, this.messages);
  final List<Conversation> conversations;
  final Map<String, List<Message>> messages;
  @override
  Future<List<Conversation>> loadConversations() async => conversations;
  @override
  Future<List<Message>> loadMessages(
    String conversationId, {
    int? limit,
  }) async => messages[conversationId] ?? const [];
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected history snapshot operation');
}

/// One sent event, with the attachment reference that went with it.
typedef _Sent = ({DeviceSyncEvent event, MediaObject? attachment});

void main() {
  late HiddenVolumeStorage storage;
  late List<_Sent> sent;
  final alice = _id(0xA1);
  final bob = _id(0xB2);

  Future<bool> post(DeviceSyncEvent e, {MediaObject? attachment}) async {
    sent.add((event: e, attachment: attachment));
    return true;
  }

  Future<void> addMessage(
    NodeId peer,
    String id,
    String body, {
    int atMs = 1000,
    String? contentId,
    List<InlineCustomEmoji> emoji = const [],
  }) => storage.appendMessage(
    Message(
      id: id,
      conversationId: peer.hex,
      direction: MessageDirection.incoming,
      body: body,
      timestamp: DateTime.fromMillisecondsSinceEpoch(atMs),
      fileContentId: contentId,
      fileName: contentId == null ? null : 'photo.jpg',
      fileSize: contentId == null ? null : 4096,
      customEmoji: emoji,
    ),
  );

  setUp(() async {
    storage = _storage();
    await storage.open(password: 'pw', createIfMissing: true);
    sent = [];
    await storage.upsertContact(
      Contact(nodeId: alice, name: 'Alice', status: ContactStatus.accepted),
    );
    await storage.upsertContact(
      Contact(nodeId: bob, name: 'Bob', status: ContactStatus.blocked),
    );
  });

  List<DeviceSyncEvent> of(DeviceSyncKind kind) => [
    for (final s in sent)
      if (s.event.kind == kind) s.event,
  ];

  Future<DeviceHistoryReplay> replay(DeviceHistoryAsk ask) =>
      replayHistoryForAsk(
        ask: ask,
        storage: storage,
        post: post,
        // Nothing here is measuring cadence, and a real pause would make every
        // case in this file wait out a timer it does not care about.
        pause: Duration.zero,
      );

  const everything = DeviceHistoryAsk(fromDeviceHex: 'aa');

  test(
    'history carries an independent policy at its original revision',
    () async {
      const at = 1700000000000;
      final contact = (await storage.getContact(alice))!;
      await storage.upsertContact(
        contact.copyWith(
          disappearingTtlSeconds: 60,
          disappearingSetAtMs: at,
          disappearingSetBy: alice.hex,
        ),
      );
      await addMessage(alice, 'policy-history', 'text');
      await replay(everything);
      final policy = of(
        DeviceSyncKind.contactUp,
      ).singleWhere((e) => e.key == 'd:${alice.hex}');
      expect(policy.tsMs, at);
      expect(policy.payload['dsa'], at);
      expect(policy.payload['dtl'], 60);
      expect(
        of(DeviceSyncKind.contactUp).where((e) => e.key == 'd:${bob.hex}'),
        isEmpty,
      );
    },
  );

  test(
    'completed outgoing history retains terminal delivery state without moving time',
    () {
      for (final status in [MessageStatus.delivered, MessageStatus.failed]) {
        for (final cid in [null, 'already-offered-file']) {
          final message = Message(
            id: 'historical',
            conversationId: alice.hex,
            direction: MessageDirection.outgoing,
            body: 'old outgoing',
            timestamp: DateTime.fromMillisecondsSinceEpoch(1234),
            status: status,
            fileContentId: cid,
          );
          final event = deviceMirrorOf(alice.hex, message).event;
          expect(event.payload['st'], status.name);
          expect(event.tsMs, 1234);
        }
      }
    },
  );

  test('pending outgoing copies carry no terminal status claim', () {
    for (final status in [MessageStatus.sending, MessageStatus.sent]) {
      final event = deviceMirrorOf(
        alice.hex,
        Message(
          id: 'unfinished',
          conversationId: alice.hex,
          direction: MessageDirection.outgoing,
          body: 'still needs delivery',
          timestamp: DateTime.fromMillisecondsSinceEpoch(1234),
          status: status,
        ),
      ).event;
      expect(event.payload, isNot(contains('st')));
    }
    final incoming = deviceMirrorOf(
      alice.hex,
      Message(
        id: 'incoming',
        conversationId: alice.hex,
        direction: MessageDirection.incoming,
        body: 'received',
        timestamp: DateTime.fromMillisecondsSinceEpoch(1234),
        status: MessageStatus.delivered,
      ),
    ).event;
    expect(incoming.payload, isNot(contains('st')));
  });

  test(
    'bounded durable batches preserve the sequential history and attachments',
    () async {
      for (var i = 0; i < 53; i++) {
        await addMessage(
          alice,
          'batch-$i',
          'row $i',
          atMs: i + 10,
          contentId: i == 7 ? 'batch-file' : null,
        );
      }
      await storage.setReadMarker(alice.hex, 90);
      await storage.appendCallLogEntry(
        const CallLogEntry(
          id: 'batch-call',
          peerHex: 'a1',
          outgoing: true,
          video: false,
          outcome: CallLogOutcome.completed,
          atMs: 200,
        ),
        cap: 100,
      );
      final sequential = await replay(everything);
      final original = List<_Sent>.of(sent);
      sent.clear();
      final sizes = <int>[];
      final batched = await replayHistoryForAsk(
        ask: everything,
        storage: storage,
        post: (_, {attachment}) async =>
            fail('the batch path must not fall back to one-row posts'),
        pause: Duration.zero,
        postBatch: (rows) async {
          sizes.add(rows.length);
          sent.addAll(rows);
          return List.filled(rows.length, true);
        },
      );
      expect(sizes, [25, 25, 9]);
      expect(
        sent.map((r) => r.event.toBody()),
        original.map((r) => r.event.toBody()),
      );
      expect(
        sent.map((r) => r.attachment?.cid),
        original.map((r) => r.attachment?.cid),
      );
      expect(batched.messages, sequential.messages);
      expect(batched.contacts, sequential.contacts);
      expect(batched.calls, sequential.calls);
      expect(batched.readMarks, sequential.readMarks);
      expect(batched.stoppedEarly, isFalse);
    },
  );

  int preparedBytes(DeviceMessageMirror row) => utf8
      .encode(
        jsonEncode({
          'body': row.event.toBody(),
          if (row.attachment != null)
            'att': row.attachment!.toLegacyAttachmentCanonical(),
        }),
      )
      .length;

  test(
    'byte-bounded replay preserves UTF-8, escaping and media intact',
    () async {
      await addMessage(alice, 'unicode', 'Я"\n\\' * 70);
      await addMessage(alice, 'oversized', '😀' * 2000);
      await storage.appendMessage(
        Message(
          id: 'preview',
          conversationId: alice.hex,
          direction: MessageDirection.incoming,
          body: 'file',
          timestamp: DateTime.fromMillisecondsSinceEpoch(2000),
          fileContentId: 'ab' * 32,
          fileName: 'фото.jpg',
          fileSize: 9000,
          thumb: base64Encode(List.filled(1500, 42)),
        ),
      );
      final originalReport = await replay(everything);
      final original = List<_Sent>.of(sent);
      final cohorts = <List<DeviceMessageMirror>>[];
      final report = await replayHistoryForAsk(
        ask: everything,
        storage: storage,
        post: post,
        batch: 64,
        batchBytes: 900,
        pause: Duration.zero,
        postBatch: (rows) async {
          cohorts.add(List.of(rows));
          return List.filled(rows.length, true);
        },
      );
      final received = cohorts.expand((rows) => rows).toList();
      expect(
        received.map((r) => r.event.toBody()),
        original.map((r) => r.event.toBody()),
      );
      expect(
        received.map((r) => r.attachment?.toLegacyAttachmentCanonical()),
        original.map((r) => r.attachment?.toLegacyAttachmentCanonical()),
      );
      expect(cohorts.any((rows) => rows.length > 1), true);
      expect(
        cohorts.any(
          (rows) => rows.length == 1 && preparedBytes(rows.single) > 900,
        ),
        true,
      );
      for (final rows in cohorts) {
        expect(rows.length, lessThanOrEqualTo(64));
        final bytes = rows.fold<int>(0, (n, row) => n + preparedBytes(row));
        expect(bytes <= 900 || rows.length == 1, true);
      }
      expect(report.messages, originalReport.messages);
      expect(report.contacts, originalReport.contacts);
      expect(report.stoppedEarly, false);
    },
  );

  Future<(DeviceHistoryAsk, int)> largeReplayFixture() async {
    await addMessage(alice, 'large-a', '😀' * 2000);
    await addMessage(alice, 'large-b', '😀' * 2000);
    final ask = DeviceHistoryAsk(
      fromDeviceHex: 'aa',
      peers: [alice.hex],
      callLog: false,
      readMarks: false,
    );
    await replayHistoryForAsk(
      ask: ask,
      storage: storage,
      post: post,
      pause: Duration.zero,
    );
    final contacts = sent
        .where((row) => row.event.kind == DeviceSyncKind.contactUp)
        .toList();
    expect(contacts, hasLength(2));
    final budget =
        contacts.fold<int>(0, (n, row) => n + preparedBytes(row)) + 1;
    expect(
      sent
          .where((row) => row.event.kind == DeviceSyncKind.msgMirror)
          .every((row) => preparedBytes(row) > budget),
      true,
    );
    sent.clear();
    return (ask, budget);
  }

  test(
    'cancellation during byte flush does not publish the waiting oversized row',
    () async {
      final (ask, budget) = await largeReplayFixture();
      var cancelled = false, calls = 0;
      final report = await replayHistoryForAsk(
        ask: ask,
        storage: storage,
        post: post,
        batch: 64,
        batchBytes: budget,
        pause: Duration.zero,
        cancelled: () => cancelled,
        postBatch: (rows) async {
          calls++;
          sent.addAll(rows);
          cancelled = true;
          return List.filled(rows.length, true);
        },
      );
      expect(calls, 1);
      expect(report.messages, 0);
      expect(report.contacts, 1);
      expect(report.stoppedEarly, true);
      expect(sent.every((r) => r.event.kind == DeviceSyncKind.contactUp), true);
    },
  );

  test(
    'byte flush waits for backlog room before posting the waiting row',
    () async {
      final (ask, budget) = await largeReplayFixture();
      final entered = Completer<void>(), room = Completer<void>();
      var calls = 0, roomCalls = 0;
      final replaying = replayHistoryForAsk(
        ask: ask,
        storage: storage,
        post: post,
        batch: 64,
        batchBytes: budget,
        pause: Duration.zero,
        postBatch: (rows) async {
          calls++;
          sent.addAll(rows);
          return List.filled(rows.length, true);
        },
        awaitRoom: () {
          roomCalls++;
          if (roomCalls == 1) {
            entered.complete();
            return room.future;
          }
          return Future.value();
        },
      );
      try {
        await entered.future.timeout(const Duration(seconds: 2));
        expect(calls, 1);
      } finally {
        room.complete();
      }
      final report = await replaying;
      expect(calls, 3);
      expect(roomCalls, 3);
      expect(report.messages, 2);
      expect(report.stoppedEarly, false);
    },
  );

  test(
    'partial refusal at a byte boundary posts no later oversized row',
    () async {
      final (ask, budget) = await largeReplayFixture();
      var calls = 0;
      final report = await replayHistoryForAsk(
        ask: ask,
        storage: storage,
        post: post,
        batch: 64,
        batchBytes: budget,
        pause: Duration.zero,
        postBatch: (rows) async {
          calls++;
          expect(rows, hasLength(2));
          return [true, false];
        },
      );
      expect(calls, 1);
      expect(report.messages, 0);
      expect(report.stoppedEarly, true);
    },
  );

  test(
    'non-positive byte budgets are refused before producing history',
    () async {
      for (final bytes in [0, -1]) {
        await expectLater(
          replayHistoryForAsk(
            ask: everything,
            storage: storage,
            post: post,
            batchBytes: bytes,
            pause: Duration.zero,
          ),
          throwsArgumentError,
        );
      }
      expect(sent, isEmpty);
    },
  );

  for (final commitMs in [40, 500]) {
    test('durable batch overlaps cadence with a ${commitMs}ms commit', () async {
      for (var i = 0; i < 3; i++) {
        await addMessage(alice, 'cadence-$i', 'row');
      }
      final view = _HistorySnapshot(await storage.loadConversations(), {
        alice.hex: await storage.loadMessages(alice.hex),
      });
      fakeAsync((async) {
        final room = Completer<void>();
        final roomAt = <int>[];
        var finished = false, committed = false;
        var commits = 0;
        replayHistoryForAsk(
          ask: DeviceHistoryAsk(
            fromDeviceHex: 'aa',
            peers: [alice.hex],
            callLog: false,
            readMarks: false,
          ),
          storage: view,
          post: post,
          batch: 5,
          pause: const Duration(milliseconds: 150),
          postBatch: (rows) {
            commits++;
            return Future.delayed(Duration(milliseconds: commitMs), () {
              committed = true;
              return List.filled(rows.length, true);
            });
          },
          awaitRoom: () {
            roomAt.add(async.elapsed.inMilliseconds);
            return room.future;
          },
        ).then((report) {
          expect(report.messages, 3);
          expect(report.stoppedEarly, isFalse);
          finished = true;
        });
        async.flushMicrotasks();
        expect(
          commits,
          1,
          reason: 'the timed append must actually have started',
        );
        final boundaryMs = commitMs > 150 ? commitMs : 150;
        async.elapse(Duration(milliseconds: boundaryMs - 1));
        expect(roomAt, isEmpty);
        async.elapse(const Duration(milliseconds: 1));
        expect(committed, isTrue);
        expect(
          roomAt,
          [boundaryMs],
          reason:
              'durable work consumes the cadence budget instead of adding to it',
        );
        expect(
          finished,
          isFalse,
          reason: 'backlog admission is still mandatory',
        );
        room.complete();
        async.flushMicrotasks();
        expect(finished, isTrue);
        expect(async.nonPeriodicTimerCount, 0);
      });
    });
  }

  test('a host without backlog admission keeps its trailing pause', () async {
    for (var i = 0; i < 3; i++) {
      await addMessage(alice, 'fallback-$i', 'row');
    }
    final view = _HistorySnapshot(await storage.loadConversations(), {
      alice.hex: await storage.loadMessages(alice.hex),
    });
    fakeAsync((async) {
      var finished = false;
      replayHistoryForAsk(
        ask: DeviceHistoryAsk(
          fromDeviceHex: 'aa',
          peers: [alice.hex],
          callLog: false,
          readMarks: false,
        ),
        storage: view,
        post: post,
        batch: 5,
        pause: const Duration(milliseconds: 150),
        postBatch: (rows) => Future.delayed(
          const Duration(milliseconds: 500),
          () => List.filled(rows.length, true),
        ),
      ).then((_) => finished = true);
      async.flushMicrotasks();
      async.elapse(const Duration(milliseconds: 649));
      expect(finished, isFalse);
      async.elapse(const Duration(milliseconds: 1));
      expect(finished, isTrue);
    });
  });

  for (final throws in [false, true]) {
    test('failed paced batch cancels its timer (throws=$throws)', () async {
      for (var i = 0; i < 3; i++) {
        await addMessage(alice, 'refused-cadence-$i', 'row');
      }
      final view = _HistorySnapshot(await storage.loadConversations(), {
        alice.hex: await storage.loadMessages(alice.hex),
      });
      fakeAsync((async) {
        var done = false, failed = false, roomCalled = false;
        replayHistoryForAsk(
          ask: DeviceHistoryAsk(
            fromDeviceHex: 'aa',
            peers: [alice.hex],
            callLog: false,
            readMarks: false,
          ),
          storage: view,
          post: post,
          batch: 5,
          pause: const Duration(milliseconds: 150),
          postBatch: (rows) =>
              Future.delayed(const Duration(milliseconds: 40), () {
                if (throws) throw StateError('injected batch failure');
                return List.filled(rows.length, false);
              }),
          awaitRoom: () async {
            roomCalled = true;
          },
        ).then(
          (report) {
            expect(report.stoppedEarly, isTrue);
            expect(report.messages, 0);
            done = true;
          },
          onError: (Object _) {
            failed = true;
          },
        );
        async.flushMicrotasks();
        async.elapse(const Duration(milliseconds: 40));
        expect(failed, throws);
        expect(done, !throws);
        expect(roomCalled, isFalse);
        expect(async.nonPeriodicTimerCount, 0);
      });
    });
  }

  test(
    'batch progress waits for durable completion and backlog room',
    () async {
      for (var i = 0; i < 6; i++) {
        await addMessage(alice, 'gate-$i', 'row');
      }
      final entered = Completer<void>(), commit = Completer<List<bool>>();
      final roomEntered = Completer<void>(), room = Completer<void>();
      final progress = <int>[];
      var calls = 0, finished = false;
      final replaying =
          replayHistoryForAsk(
            ask: DeviceHistoryAsk(fromDeviceHex: 'aa', peers: [alice.hex]),
            storage: storage,
            post: post,
            batch: 5,
            pause: Duration.zero,
            onProgress: progress.add,
            postBatch: (rows) {
              calls++;
              if (calls == 1) {
                entered.complete();
                return commit.future;
              }
              return Future.value(List.filled(rows.length, true));
            },
            awaitRoom: () {
              roomEntered.complete();
              return room.future;
            },
          ).then((r) {
            finished = true;
            return r;
          });
      await entered.future;
      expect(progress, isEmpty);
      expect(finished, isFalse);
      commit.complete(List.filled(5, true));
      await roomEntered.future;
      expect(progress, [1, 2, 3, 4, 5]);
      expect(calls, 1);
      expect(finished, isFalse);
      room.complete();
      final report = await replaying;
      expect(calls, 2);
      expect(report.messages, 6);
      expect(report.contacts, 1);
      expect(progress, [1, 2, 3, 4, 5, 6, 7, 8]);
    },
  );

  test(
    'partial batch refusal counts only committed rows and stops later batches',
    () async {
      for (var i = 0; i < 8; i++) {
        await addMessage(alice, 'partial-$i', 'row');
      }
      var calls = 0;
      final progress = <int>[];
      final report = await replayHistoryForAsk(
        ask: DeviceHistoryAsk(fromDeviceHex: 'aa', peers: [alice.hex]),
        storage: storage,
        post: post,
        batch: 5,
        pause: Duration.zero,
        onProgress: progress.add,
        postBatch: (rows) async {
          calls++;
          return [false, true, true, false, true];
        },
      );
      expect(calls, 1);
      expect(report.stoppedEarly, isTrue);
      expect(report.contacts, 0);
      expect(report.messages, 2);
      expect(progress, [1, 2, 3]);
    },
  );

  test('cancellation discards an unpublished partial batch', () async {
    await addMessage(alice, 'cancel-buffer', 'row');
    var cancelled = false, calls = 0;
    final report = await replayHistoryForAsk(
      ask: DeviceHistoryAsk(fromDeviceHex: 'aa', peers: [alice.hex]),
      storage: storage,
      post: post,
      pause: Duration.zero,
      cancelled: () => cancelled,
      mirrorMessage: (peer, message, files) async {
        cancelled = true;
        return deviceMirrorOf(peer, message);
      },
      postBatch: (rows) async {
        calls++;
        return List.filled(rows.length, true);
      },
    );
    expect(calls, 0);
    expect(report.contacts, 0);
    expect(report.messages, 0);
    expect(report.stoppedEarly, isTrue);
  });

  test(
    'cancellation during commit counts committed rows but posts no more',
    () async {
      for (var i = 0; i < 8; i++) {
        await addMessage(alice, 'cancel-commit-$i', 'row');
      }
      var cancelled = false, calls = 0;
      final report = await replayHistoryForAsk(
        ask: DeviceHistoryAsk(fromDeviceHex: 'aa', peers: [alice.hex]),
        storage: storage,
        post: post,
        batch: 5,
        pause: Duration.zero,
        cancelled: () => cancelled,
        postBatch: (rows) async {
          calls++;
          cancelled = true;
          return List.filled(rows.length, true);
        },
      );
      expect(calls, 1);
      expect(report.contacts, 1);
      expect(report.messages, 3);
      expect(report.stoppedEarly, isTrue);
    },
  );

  test(
    'malformed batch results and batch storage errors are not successes',
    () async {
      for (final malformed in [true, false]) {
        final progress = <int>[];
        await expectLater(
          replayHistoryForAsk(
            ask: everything,
            storage: storage,
            post: post,
            pause: Duration.zero,
            onProgress: progress.add,
            postBatch: (_) async {
              if (malformed) return [];
              throw StateError('injected commit failure');
            },
          ),
          throwsStateError,
        );
        expect(progress, isEmpty);
      }
      await expectLater(
        replayHistoryForAsk(
          ask: everything,
          storage: storage,
          post: post,
          batch: 0,
        ),
        throwsArgumentError,
      );
    },
  );

  test('a chat with one of my own devices is not handed over', () async {
    // On the receiver it would be a chat with its sibling — or with itself.
    final sibling = _id(0x5B);
    await storage.upsertContact(
      Contact(nodeId: sibling, status: ContactStatus.pendingOutgoing),
    );
    await addMessage(sibling, 'own', 'offer', contentId: 'c1');
    await addMessage(alice, 'm1', 'first');

    final report = await replayHistoryForAsk(
      ask: everything,
      storage: storage,
      post: post,
      pause: Duration.zero,
      isOwnDevice: (peer) async => peer == sibling,
    );

    final touched = {
      for (final s in sent)
        s.event.payload['peer'] as String? ??
            (s.event.key.startsWith('s:')
                ? s.event.key.substring(2)
                : s.event.key),
    };
    expect(
      touched,
      isNot(contains(sibling.hex)),
      reason: 'the replay handed over a chat with my own device',
    );
    expect(touched, contains(alice.hex), reason: 'premise: others still go');
    expect(report.conversations, 2, reason: 'alice and bob, not the sibling');
  });

  test(
    'a full ask carries the conversations, the contacts and the calls',
    () async {
      await addMessage(alice, 'm1', 'first', atMs: 1000);
      await addMessage(alice, 'm2', 'second', atMs: 2000);
      await addMessage(bob, 'm3', 'from bob', atMs: 3000);
      await storage.setReadMarker(alice.hex, 2000);
      await storage.appendCallLogEntry(
        const CallLogEntry(
          id: 'call-1',
          peerHex: 'a1',
          outgoing: true,
          video: false,
          outcome: CallLogOutcome.completed,
          atMs: 5000,
        ),
        cap: 100,
      );

      final report = await replay(everything);

      expect(report.conversations, 2);
      expect(report.messages, 3);
      expect(report.contacts, 2);
      expect(report.calls, 1);
      expect(report.readMarks, 1);
      expect(report.stoppedEarly, isFalse);
      expect(of(DeviceSyncKind.msgMirror).map((e) => e.key), {
        'm1',
        'm2',
        'm3',
      });
    },
  );

  test('backfill carries portable logical read marks independently of dates', () async {
    await addMessage(alice, 'read-row', 'received', atMs: 2000);
    await storage.setReadPosition(alice.hex, alice.hex, 5);
    await storage.setReadMarker(alice.hex, 9000);
    final report = await replay(everything);
    final logical = of(DeviceSyncKind.readPosition).single;
    expect(deviceReadPosition(logical)?.conversationId, alice.hex);
    expect(deviceReadPosition(logical)?.seq, 5);
    expect(of(DeviceSyncKind.readMark).single.tsMs, 9000);
    expect(report.readMarks, 2);
  });

  /// THE RULE THAT KEEPS A BACKFILL FROM BEING A ROLLBACK.
  ///
  /// The container records what a contact's status IS and never when it was
  /// decided, so a replay has no honest "when" to carry. Stamped with the wall
  /// clock, every stale value becomes the newest thing the fold has ever seen —
  /// an accepted contact put back to blocked, with nothing to say so. Message
  /// mirrors are the opposite case: keyed by message id, so their real
  /// timestamp conflicts with nothing and IS where the message sits in the
  /// conversation.
  test(
    'contact rows can only fill a gap; message rows keep their real time',
    () async {
      await addMessage(alice, 'm1', 'first', atMs: 1700000000000);
      final before = DateTime.now().millisecondsSinceEpoch;

      await replay(everything);

      for (final e in of(DeviceSyncKind.contactUp)) {
        expect(
          e.tsMs,
          lessThan(before),
          reason:
              'a replayed contact row stamped anywhere near now would beat a '
              'real decision this device made and silently undo it',
        );
        expect(e.tsMs, greaterThan(0));
      }
      expect(
        of(DeviceSyncKind.msgMirror).single.tsMs,
        1700000000000,
        reason: 'a mirror stamped with anything else moves the message in time',
      );
    },
  );

  /// NEWEST FIRST. "The last fifty" means the fifty a person sees on opening
  /// the chat, and `loadMessages` returns oldest-first — so the obvious take()
  /// hands back exactly the wrong end of the conversation.
  test(
    'a bounded ask takes the NEWEST messages of each conversation',
    () async {
      for (var i = 1; i <= 5; i++) {
        await addMessage(alice, 'm$i', 'body $i', atMs: 1000 * i);
      }
      await replay(
        const DeviceHistoryAsk(fromDeviceHex: 'aa', perConversation: 2),
      );
      expect(of(DeviceSyncKind.msgMirror).map((e) => e.key).toList(), [
        'm4',
        'm5',
      ]);
    },
  );

  /// CONTROL for the bound: with no cap every message travels, so the guard
  /// above is measuring the cap and not an empty conversation.
  test('an unbounded ask takes all of them', () async {
    for (var i = 1; i <= 5; i++) {
      await addMessage(alice, 'm$i', 'body $i', atMs: 1000 * i);
    }
    await replay(everything);
    expect(of(DeviceSyncKind.msgMirror), hasLength(5));
  });

  test('a narrowed ask carries only the conversations it named', () async {
    await addMessage(alice, 'm1', 'hers');
    await addMessage(bob, 'm2', 'his');
    final report = await replay(
      DeviceHistoryAsk(fromDeviceHex: 'aa', peers: [alice.hex]),
    );
    expect(report.conversations, 1);
    expect(of(DeviceSyncKind.msgMirror).single.key, 'm1');
    expect(
      of(DeviceSyncKind.contactUp).map((e) => e.key),
      isNot(contains(bob.hex)),
      reason: 'a conversation that was not asked for must not travel either',
    );
  });

  /// CONTACTS ARE NOT A CHOICE. A device holding the messages of a
  /// conversation without the contact behind it refuses the next message that
  /// arrives in it — and, until F54, deleted that message from the mailbox for
  /// the whole family while doing so.
  test(
    'every carried conversation carries its contact AND its status',
    () async {
      await addMessage(bob, 'm1', 'hi');
      await replay(everything);
      final keys = of(DeviceSyncKind.contactUp).map((e) => e.key).toSet();
      expect(keys, contains(bob.hex));
      expect(keys, contains('s:${bob.hex}'));
      final status = of(
        DeviceSyncKind.contactUp,
      ).firstWhere((e) => e.key == 's:${bob.hex}');
      expect(status.payload['status'], 'blocked');
    },
  );

  group('files', () {
    test(
      'asked for → the row carries the reference that unlocks the bytes',
      () async {
        await addMessage(alice, 'm1', '', contentId: 'cid-1');
        await replay(everything);
        final row = sent.firstWhere(
          (s) => s.event.kind == DeviceSyncKind.msgMirror,
        );
        expect(row.event.payload['cid'], 'cid-1');
        expect(row.attachment?.cid, 'cid-1');
      },
    );

    /// Off, the row still travels — a conversation missing every picture is
    /// still the conversation, and dropping the message outright would be a
    /// hole the person was never offered.
    test(
      'not asked for → the row still travels, without the reference',
      () async {
        await addMessage(alice, 'm1', '', contentId: 'cid-1');
        await replay(const DeviceHistoryAsk(fromDeviceHex: 'aa', files: false));
        final row = sent.firstWhere(
          (s) => s.event.kind == DeviceSyncKind.msgMirror,
        );
        expect(row.event.payload['cid'], 'cid-1');
        expect(
          row.attachment,
          isNull,
          reason:
              'no reference means no pull, which is what "not the files" is',
        );
      },
    );
  });

  test(
    'the replay waits for room between batches, not only for a pause',
    () async {
      // A full copy at the fixed pause overran the siblings' 256-frame
      // replication backlog, and a backed-up sibling has its queued replication
      // dropped. The room check is what paces a big history.
      for (var i = 1; i <= 60; i++) {
        await addMessage(alice, 'm$i', 'body $i', atMs: 1000 * i);
      }
      final sentWhenAsked = <int>[];
      var held = true;
      final release = Completer<void>();
      final replaying = replayHistoryForAsk(
        ask: everything,
        storage: storage,
        post: post,
        pause: Duration.zero,
        batch: 25,
        awaitRoom: () async {
          sentWhenAsked.add(sent.length);
          if (held) await release.future;
        },
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(sentWhenAsked, [25], reason: 'asked at the first batch boundary');
      expect(sent.length, 25, reason: 'and nothing more went while it waited');
      held = false;
      release.complete();
      final report = await replaying;
      expect(report.messages, 60);
      expect(sentWhenAsked.length, greaterThanOrEqualTo(2));
    },
  );

  group('stopping', () {
    test('a cancel stops the walk and the report SAYS it stopped', () async {
      for (var i = 1; i <= 20; i++) {
        await addMessage(alice, 'm$i', 'body $i', atMs: 1000 * i);
      }
      var seen = 0;
      final report = await replayHistoryForAsk(
        ask: everything,
        storage: storage,
        post: post,
        pause: Duration.zero,
        cancelled: () => ++seen > 5,
      );
      expect(report.stoppedEarly, isTrue);
      expect(
        report.messages,
        lessThan(20),
        reason: 'a cancel that carries everything anyway is not a cancel',
      );
    });

    /// A post that does not happen must not be counted. A replay reporting
    /// rows it never sent is the "partial copy that claims to be whole" this
    /// campaign keeps finding.
    test('a post that fails stops, and its row is not counted', () async {
      await addMessage(alice, 'm1', 'one');
      await addMessage(alice, 'm2', 'two');
      final report = await replayHistoryForAsk(
        ask: everything,
        storage: storage,
        post: (e, {attachment}) async => false,
        pause: Duration.zero,
      );
      expect(report.stoppedEarly, isTrue);
      expect(report.messages, 0);
      expect(report.contacts, 0);
    });

    /// CONTROL. Without it the two guards above would also pass on a walk that
    /// never sends anything at all.
    test('nothing in the way → nothing is reported as stopped', () async {
      await addMessage(alice, 'm1', 'one');
      final report = await replay(everything);
      expect(report.stoppedEarly, isFalse);
      expect(report.messages, 1);
    });
  });

  test(
    'text and file mirrors carry reply target and forwarding attribution',
    () {
      for (final cid in [null, 'content-ref']) {
        final mirror = deviceMirrorOf(
          alice.hex,
          Message(
            id: 'annotated',
            conversationId: alice.hex,
            direction: MessageDirection.outgoing,
            body: 'reply',
            timestamp: DateTime.fromMillisecondsSinceEpoch(1000),
            replyToId: 'original-message',
            forwardedFrom: 'Original author',
            fileContentId: cid,
          ),
        );
        expect(mirror.event.payload['r'], 'original-message');
        expect(mirror.event.payload['fw'], 'Original author');
      }
    },
  );

  /// The drift this builder was introduced to remove: the archive kept its own
  /// copy of this field list and had already lost the inline custom emoji the
  /// live emit carries.
  test('one mirror builder — inline custom emoji travel', () async {
    const glyph = InlineCustomEmoji(offset: 5, dataB64: 'AAECAw==');
    final mirror = deviceMirrorOf(
      alice.hex,
      Message(
        id: 'm1',
        conversationId: alice.hex,
        direction: MessageDirection.incoming,
        body: 'look $kInlineCustomEmojiFallback',
        timestamp: DateTime.fromMillisecondsSinceEpoch(1000),
        customEmoji: const [glyph],
      ),
    );
    expect(mirror.event.payload['ce'], isNotNull);
    expect(
      parseInlineCustomEmoji(
        'look $kInlineCustomEmojiFallback',
        mirror.event.payload['ce'],
      ),
      hasLength(1),
    );
  });

  /// THE RESPONDER'S WHOLE DECISION. Every refusal here was a way to get this
  /// wrong, and three of them would have been silent.
  group('which asks a device answers', () {
    DeviceSyncEvent askEvent({
      required String by,
      required String to,
      int tsMs = 5000,
    }) => DeviceHistoryAsk(
      fromDeviceHex: to,
    ).toEvent(byDeviceHex: by, tsMs: tsMs);

    test('an ask addressed to me, never served → answer it', () {
      expect(
        historyAskToServe(
          event: askEvent(by: 'bb', to: 'aa'),
          myAddresses: const {'aa'},
          alreadyServedMs: null,
        ),
        isNotNull,
      );
    });

    /// The folded device-sync state is replayed into the appliers on EVERY
    /// bridge build. An answered ask that left no record would be answered
    /// again on every app start — a full history re-posted into the shared log
    /// on every launch, for as long as the row lived.
    test('an ask already served is not served again', () {
      expect(
        historyAskToServe(
          event: askEvent(by: 'bb', to: 'aa', tsMs: 5000),
          myAddresses: const {'aa'},
          alreadyServedMs: 5000,
        ),
        isNull,
      );
    });

    /// CONTROL for the watermark: pressing the button again must work, or
    /// the guard above would also pass on a device that answers nothing ever
    /// again.
    test('a NEWER ask from the same device is served', () {
      expect(
        historyAskToServe(
          event: askEvent(by: 'bb', to: 'aa', tsMs: 5001),
          myAddresses: const {'aa'},
          alreadyServedMs: 5000,
        ),
        isNotNull,
      );
    });

    /// Every device sees this row. Without the address check each of them
    /// answers at once, every one posting a full copy into the same log.
    test('an ask addressed to another device is not mine to answer', () {
      expect(
        historyAskToServe(
          event: askEvent(by: 'bb', to: 'cc'),
          myAddresses: const {'aa'},
          alreadyServedMs: null,
        ),
        isNull,
      );
    });

    test('my own ask, echoed back by the log, is not an ask of me', () {
      expect(
        historyAskToServe(
          event: askEvent(by: 'aa', to: 'aa'),
          myAddresses: const {'aa'},
          alreadyServedMs: null,
        ),
        isNull,
      );
    });

    /// THE MASTER HAS TWO NAMES, and a linked device knows only one of them.
    ///
    /// A device group's owner is the IDENTITY and is never in the member list,
    /// so the master's own device id is a name no linked device can see — the
    /// only name its screen can put on that row is the identity. Measured on
    /// the two-device stand: an ask addressed that way went unanswered, and
    /// nothing anywhere said why.
    test('the master answers to the identity a linked device names it by', () {
      expect(
        historyAskToServe(
          event: askEvent(by: 'bb', to: 'identity'),
          myAddresses: const {'aa', 'identity'},
          alreadyServedMs: null,
        ),
        isNotNull,
      );
    });

    /// CONTROL, and the reason the addresses are a set rather than a widening.
    /// A LINKED device holds one address and must not answer to the identity,
    /// or every device of the identity would answer an ask meant for the
    /// master — each posting its own full copy into the same shared log.
    test('a linked device does NOT answer to the identity', () {
      expect(
        historyAskToServe(
          event: askEvent(by: 'bb', to: 'identity'),
          myAddresses: const {'aa'},
          alreadyServedMs: null,
        ),
        isNull,
      );
    });

    test('a payload this build cannot act on is refused, not guessed at', () {
      expect(
        historyAskToServe(
          event: const DeviceSyncEvent(
            kind: DeviceSyncKind.historyAsk,
            key: 'bb',
            tsMs: 5000,
            payload: {},
          ),
          myAddresses: const {'aa'},
          alreadyServedMs: null,
        ),
        isNull,
      );
    });

    test('an event of another kind is not an ask', () {
      expect(
        historyAskToServe(
          event: const DeviceSyncEvent(
            kind: DeviceSyncKind.contactUp,
            key: 'bb',
            tsMs: 5000,
            payload: {'from': 'aa'},
          ),
          myAddresses: const {'aa'},
          alreadyServedMs: null,
        ),
        isNull,
      );
    });
  });

  group('the ask itself', () {
    test('a full copy is the smallest payload, and survives a round trip', () {
      const ask = DeviceHistoryAsk(fromDeviceHex: 'deadbeef');
      final back = DeviceHistoryAsk.fromPayload(ask.toPayload())!;
      expect(back.fromDeviceHex, 'deadbeef');
      expect(back.peers, isNull);
      expect(back.perConversation, isNull);
      expect(back.callLog, isTrue);
      expect(back.readMarks, isTrue);
      expect(back.files, isTrue);
    });

    test('a narrowed ask survives a round trip', () {
      const ask = DeviceHistoryAsk(
        fromDeviceHex: 'deadbeef',
        peers: ['aa', 'bb'],
        perConversation: 50,
        callLog: false,
        readMarks: false,
        files: false,
      );
      final back = DeviceHistoryAsk.fromPayload(ask.toPayload())!;
      expect(back.peers, ['aa', 'bb']);
      expect(back.perConversation, 50);
      expect(back.callLog, isFalse);
      expect(back.readMarks, isFalse);
      expect(back.files, isFalse);
    });

    /// An ask that names no target is not a narrower ask — it is a demand
    /// every device in the group would answer at once, each posting a full
    /// copy into the same shared log.
    test('an ask with no target is refused, not widened', () {
      expect(DeviceHistoryAsk.fromPayload(const {}), isNull);
      expect(DeviceHistoryAsk.fromPayload(const {'from': ''}), isNull);
    });

    /// And an ask for an EMPTY set of conversations is refused rather than
    /// read as "all of them": widening it would send a full copy on the
    /// strength of a malformed field.
    test('an ask for no conversations is refused, not widened', () {
      expect(
        DeviceHistoryAsk.fromPayload(const {'from': 'aa', 'peers': <String>[]}),
        isNull,
      );
    });

    test('only the named device answers', () {
      const ask = DeviceHistoryAsk(fromDeviceHex: 'aa');
      expect(ask.asks('aa'), isTrue);
      expect(ask.asks('bb'), isFalse);
    });
  });
}
