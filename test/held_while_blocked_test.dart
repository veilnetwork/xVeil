import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/features/chat/held_while_blocked_banner.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/event.dart';
import 'package:xveil/state/messaging.dart';

NodeId _id(int s) => NodeId(Uint8List.fromList(List.filled(32, s)));

class _Capture implements VeilTransport {
  _Capture(this._me);
  final NodeId _me;
  final _in = StreamController<InboundMessage>.broadcast();
  final sent = <(NodeId, WireKind)>[];
  @override
  Future<NodeId> nodeId() async => _me;
  @override
  Stream<InboundMessage> messages() => _in.stream;
  @override
  Future<void> send(NodeId dst, Uint8List payload, {bool anonymous = false}) async =>
      sent.add((dst, WireEnvelope.decode(payload).kind));
  @override
  Future<void> sendWithReply(NodeId dst, Uint8List payload) =>
      send(dst, payload, anonymous: true);
  @override
  Future<void> sendReply(int replyId, Uint8List payload) async {}
  @override
  Stream<int> sessionCount() => Stream.value(0);
  @override
  Future<List<PeerInfo>> peers() async => const [];
  @override
  Future<void> dispose() async => _in.close();
}

class _FailHeldStorage extends HiddenVolumeStorage {
  _FailHeldStorage(FakeKvLogStore store)
      : super(({required password, required bool create}) => store);

  bool failHeldWrite = false;
  bool failHeldRead = false;
  bool hideHeldBytes = false;
  Future<void> Function()? afterHeldRead;
  Future<void> Function()? afterReplayedMessageRead;

  @override
  Future<Uint8List?> loadFile(String fileId, {int? maxBytes}) async {
    final isHeldFile = fileId.startsWith('held-while-blocked:');
    if (isHeldFile) {
      if (failHeldRead) {
        throw const FileSystemException('Held file read refused');
      }
      if (hideHeldBytes) return null;
    }
    final bytes = await super.loadFile(fileId, maxBytes: maxBytes);
    if (isHeldFile) await afterHeldRead?.call();
    return bytes;
  }

  @override
  Future<Message?> loadMessageById(String conversationId, String messageId) async {
    final message = await super.loadMessageById(conversationId, messageId);
    if (message != null) await afterReplayedMessageRead?.call();
    return message;
  }

  @override
  Future<void> storeFile(
    String fileId,
    Uint8List bytes, {
    String? name,
    List<String> retireHints = const [],
  }) {
    if (failHeldWrite && fileId.startsWith('held-while-blocked:')) {
      throw StateError('held file write failed');
    }
    return super.storeFile(fileId, bytes, name: name, retireHints: retireHints);
  }
}

void main() {
  // A message from a blocked contact was dropped unacked, re-driven by its
  // sender, and appeared the moment the block was lifted. Owner's decision
  // (2026-09-27): keep it aside, acknowledge it, and let the person choose.
  final peer = _id(0x44);
  late FakeKvLogStore store;
  late _FailHeldStorage storage;
  late _Capture t;
  late MessagingService m;
  var nextSeq = 0;

  setUp(() async {
    nextSeq = 0;
    store = FakeKvLogStore();
    storage = _FailHeldStorage(store);
    await storage.open(password: 'pw', createIfMissing: true);
    t = _Capture(_id(1));
    m = MessagingService(t, storage)..start();
    await storage.upsertContact(
      Contact(nodeId: peer, status: ContactStatus.blocked),
    );
  });
  tearDown(() => m.dispose());

  Future<void> arrive(String id,
      {int? seq, int? sentAtMs, bool settle = true}) async {
    if (seq == null) nextSeq++;
    await m.deliverInbound(
      InboundMessage(
        src: peer,
        payload: WireEnvelope.message(
          'text $id',
          id: id,
          sentAtMs: sentAtMs ?? DateTime.now().millisecondsSinceEpoch,
          seq: seq ?? nextSeq,
        ).encode(),
        provenance: SenderProvenance.signed,
      ),
    );
    if (settle) await Future<void>.delayed(const Duration(milliseconds: 20));
  }

  Future<void> restart() async {
    await m.dispose();
    await storage.close();
    storage = _FailHeldStorage(store);
    await storage.open(password: 'pw', createIfMissing: false);
    t = _Capture(_id(1));
    m = MessagingService(t, storage)..start();
  }

  test('held aside and acknowledged, not shown', () async {
    await arrive('m1');
    expect(await storage.loadMessageById(peer.hex, 'm1'), isNull,
        reason: 'a blocked contact reached the chat');
    expect(await m.heldWhileBlocked(peer), 1);
    expect(t.sent.where((e) => e.$2 == WireKind.ack), isNotEmpty,
        reason: 'unacked, the sender re-sends it until the block lifts');
    expect((await storage.conversationSync(peer.hex)).highWater[peer.hex], 1,
        reason: 'a hole at its seq: gap-fill re-sends it into the chat the '
            'moment the block is lifted');
    expect(await storage.isBlockedMessage(peer.hex, 'm1'), isTrue);
    expect(await storage.isMessageDeleted(peer.hex, 'm1'), isFalse,
        reason: 'a local block must not look like a deletion to my devices');
    expect(await storage.deletedMessageIds(peer.hex), isEmpty);
    final recovery = await storage.loadEventsSince(peer.hex, peer.hex, 0);
    expect(recovery.single.kind, EventKind.void_);
    expect(recovery.single.id, isEmpty,
        reason: 'the recovery wire must not reveal the blocked message id');
  });

  test('after unblocking, shown only when asked', () async {
    await arrive('m1');
    await arrive('m2');
    await m.unblockContact(peer);
    expect(await storage.loadMessageById(peer.hex, 'm1'), isNull,
        reason: 'unblocking alone must not show them');
    expect(await m.releaseHeldWhileBlocked(peer), 2);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(await storage.loadMessageById(peer.hex, 'm1'), isNotNull);
    expect(await storage.loadMessageById(peer.hex, 'm2'), isNotNull);
    expect(await m.heldWhileBlocked(peer), 0);
  });

  test('a retry after unblocking waits for Show too', () async {
    await arrive('m1');
    await m.unblockContact(peer);
    await arrive('m1', seq: 1);
    expect(await storage.loadMessageById(peer.hex, 'm1'), isNull);
    expect(await m.heldWhileBlocked(peer), 1);
    expect(await m.releaseHeldWhileBlocked(peer), 1);
    expect(await storage.loadMessageById(peer.hex, 'm1'), isNotNull);
  });

  test('the retry gate survives a restart', () async {
    await arrive('m1');
    await m.unblockContact(peer);
    await restart();

    await arrive('m1', seq: 1);
    expect(await storage.loadMessageById(peer.hex, 'm1'), isNull);
    expect(await m.heldWhileBlocked(peer), 1);
    expect(await m.releaseHeldWhileBlocked(peer), 1);
    expect(await storage.loadMessageById(peer.hex, 'm1'), isNotNull);
  });

  test('a legacy message without a sequence waits for Show', () async {
    final wire = WireEnvelope.message(
      'legacy',
      id: 'old',
      sentAtMs: DateTime.now().millisecondsSinceEpoch,
    ).encode();
    Future<void> deliver() => m.deliverInbound(
          InboundMessage(
            src: peer,
            payload: wire,
            provenance: SenderProvenance.signed,
          ),
        );
    await deliver();
    await m.unblockContact(peer);
    await deliver();
    expect(await storage.loadMessageById(peer.hex, 'old'), isNull);
    expect(await m.releaseHeldWhileBlocked(peer), 1);
    expect(await storage.loadMessageById(peer.hex, 'old'), isNotNull);
  });

  test('a held copy from an earlier build also stops a retry', () async {
    final wire = WireEnvelope.message(
      'older held copy',
      id: 'earlier',
      sentAtMs: DateTime.now().millisecondsSinceEpoch,
      seq: 1,
    ).encode();
    await storage.storeFile(
      'held-while-blocked:${peer.hex}',
      Uint8List.fromList(
        utf8.encode(jsonEncode([
          {'i': 'earlier', 'w': base64Encode(wire)},
        ])),
      ),
      name: 'held-while-blocked',
    );
    await m.unblockContact(peer);
    await m.deliverInbound(
      InboundMessage(
        src: peer,
        payload: wire,
        provenance: SenderProvenance.signed,
      ),
    );
    expect(await storage.loadMessageById(peer.hex, 'earlier'), isNull);
    expect(await m.releaseHeldWhileBlocked(peer), 1);
    expect(await storage.loadMessageById(peer.hex, 'earlier'), isNotNull);
  });

  test('or deleted unread', () async {
    await arrive('m1');
    await m.unblockContact(peer);
    await m.discardHeldWhileBlocked(peer);
    expect(await m.heldWhileBlocked(peer), 0);
    expect(await storage.loadMessageById(peer.hex, 'm1'), isNull);
    await arrive('m1', seq: 1);
    expect(await storage.loadMessageById(peer.hex, 'm1'), isNull,
        reason: 'a sender retry resurrected a discarded message');
    await arrive('m2');
    expect(await storage.loadMessageById(peer.hex, 'm2'), isNotNull,
        reason: 'discarding old messages must not block new ones');
  });

  test('clearing a chat also forgets messages held while blocked', () async {
    await arrive('before-clear');
    expect(await m.heldWhileBlocked(peer), 1);

    await m.clearConversation(peer);
    await m.unblockContact(peer);

    expect(await m.heldWhileBlocked(peer), 0,
        reason: 'Show must not offer a message from cleared history');
    expect(await m.releaseHeldWhileBlocked(peer), 0);
    expect(await storage.loadMessageById(peer.hex, 'before-clear'), isNull);

    await m.blockContact(peer);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await arrive('after-clear', seq: 2);
    await m.unblockContact(peer);
    expect(await m.heldWhileBlocked(peer), 1);
    expect(await m.releaseHeldWhileBlocked(peer), 1);
    expect(await storage.loadMessageById(peer.hex, 'after-clear'), isNotNull);
  });

  test('a delayed sibling clear keeps blocked messages received later', () async {
    await arrive('before-clear', seq: 1);
    final clearedAt = DateTime.now().millisecondsSinceEpoch;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await arrive('after-clear', seq: 2);
    await arrive('old-arrived-late', seq: 3, sentAtMs: clearedAt - 1000);

    await m.applyMirroredClear(
      peer: peer,
      author: _id(2).hex,
      seq: 1,
      watermark: {peer.hex: 1},
      atMs: clearedAt,
    );

    expect(await m.heldWhileBlocked(peer), 1);
    await m.unblockContact(peer);
    expect(await m.releaseHeldWhileBlocked(peer), 1);
    expect(await storage.loadMessageById(peer.hex, 'before-clear'), isNull);
    expect(await storage.loadMessageById(peer.hex, 'after-clear'), isNotNull);
  });

  test('an observed clear erases only named blocked messages', () async {
    await arrive('observed', seq: 1);
    await arrive('outside-clear', seq: 2, sentAtMs: 1000);

    await m.applyObservedMessageDeletions(peer, {'observed', 'missing'});

    expect(await m.heldWhileBlocked(peer), 1);
    expect(await storage.isMessageDeleted(peer.hex, 'missing'), isTrue);
    await m.unblockContact(peer);
    expect(await m.releaseHeldWhileBlocked(peer), 1);
    expect(await storage.loadMessageById(peer.hex, 'observed'), isNull);
    expect(await storage.loadMessageById(peer.hex, 'outside-clear'), isNotNull);
  });

  test('deleting a chat also forgets messages held while blocked', () async {
    await arrive('before-delete');
    await m.deleteConversation(peer);
    expect(await m.heldWhileBlocked(peer), 0);
  });

  test('the 201st blocked message is dropped and acknowledged', () async {
    for (var i = 1; i <= 201; i++) {
      await arrive('m$i', settle: false);
    }
    expect(await m.heldWhileBlocked(peer), 200);
    expect((await storage.conversationSync(peer.hex)).highWater[peer.hex], 201);
    expect(t.sent.where((e) => e.$2 == WireKind.ack).length, 201);
    await m.unblockContact(peer);
    await restart();
    await arrive('m201', seq: 201);
    expect(await storage.loadMessageById(peer.hex, 'm201'), isNull);
    await arrive('m202');
    expect(await storage.loadMessageById(peer.hex, 'm202'), isNotNull);
  });

  test('a full held-file still records and acknowledges the overflow', () async {
    Future<void> large(String id, int seq) => m.deliverInbound(
      InboundMessage(
        src: peer,
        payload: WireEnvelope.message('x' * 1700000, id: id, seq: seq).encode(),
        provenance: SenderProvenance.signed,
      ),
    );

    await large('large-1', 1);
    expect(await m.heldWhileBlocked(peer), 1);
    await large('large-2', 2);
    expect(await m.heldWhileBlocked(peer), 1,
        reason: 'the whole held queue exceeded the stored-file byte limit');
    expect(await storage.isBlockedMessage(peer.hex, 'large-2'), isTrue);
    expect((await storage.conversationSync(peer.hex)).highWater[peer.hex], 2);
    expect(t.sent.where((e) => e.$2 == WireKind.ack).length, 2);

    await m.unblockContact(peer);
    await large('large-2', 2);
    expect(await storage.loadMessageById(peer.hex, 'large-2'), isNull,
        reason: 'an overflow retry appeared in the chat after unblock');
  });

  test('a held-file write fault cannot reveal a retry after unblock', () async {
    storage.failHeldWrite = true;
    await arrive('write-failed', seq: 1);
    expect(await m.heldWhileBlocked(peer), 0);
    expect(await storage.isBlockedMessage(peer.hex, 'write-failed'), isTrue);
    expect(t.sent.where((e) => e.$2 == WireKind.ack), hasLength(1));

    await m.unblockContact(peer);
    await arrive('write-failed', seq: 1);
    expect(await storage.loadMessageById(peer.hex, 'write-failed'), isNull);
  });

  test('a blocked arrival cannot replace an unreadable held queue', () async {
    await arrive('first');
    storage.failHeldRead = true;
    await arrive('during-refusal');
    storage.failHeldRead = false;
    await m.unblockContact(peer);

    expect(await m.releaseHeldWhileBlocked(peer), 1);
    expect(await storage.loadMessageById(peer.hex, 'first'), isNotNull);
    expect(
      await storage.loadMessageById(peer.hex, 'during-refusal'),
      isNull,
    );
  });

  test('Show preserves the held queue when storage refuses a read', () async {
    await arrive('first');
    await m.unblockContact(peer);
    storage.failHeldRead = true;
    await expectLater(
      m.releaseHeldWhileBlocked(peer),
      throwsA(isA<FileSystemException>()),
    );
    storage.failHeldRead = false;

    expect(await m.heldWhileBlocked(peer), 1);
    expect(await m.releaseHeldWhileBlocked(peer), 1);
    expect(await storage.loadMessageById(peer.hex, 'first'), isNotNull);
  });

  test('missing bytes for an existing held queue do not authorize a rewrite', () async {
    await arrive('first');
    storage.hideHeldBytes = true;
    await arrive('during-incomplete-read');
    await expectLater(m.heldWhileBlocked(peer), throwsFormatException);
    storage.hideHeldBytes = false;
    await m.unblockContact(peer);

    expect(await m.releaseHeldWhileBlocked(peer), 1);
    expect(await storage.loadMessageById(peer.hex, 'first'), isNotNull);
    expect(
      await storage.loadMessageById(peer.hex, 'during-incomplete-read'),
      isNull,
    );
  });

  test('discard settles after a blocked arrival already editing the queue', () async {
    await arrive('first');
    final loaded = Completer<void>();
    final resume = Completer<void>();
    storage.afterHeldRead = () async {
      storage.afterHeldRead = null;
      loaded.complete();
      await resume.future;
    };
    final arrival = arrive('second', settle: false);
    await loaded.future;
    final clearing = m.discardHeldWhileBlocked(peer);
    await Future<void>.delayed(Duration.zero);
    resume.complete();
    await Future.wait([arrival, clearing]);
    expect(await m.heldWhileBlocked(peer), 0);
  });

  test('Show keeps messages queued while its previous replay is finishing', () async {
    await arrive('first');
    await m.unblockContact(peer);
    final checked = Completer<void>();
    final resume = Completer<void>();
    storage.afterReplayedMessageRead = () async {
      storage.afterReplayedMessageRead = null;
      checked.complete();
      await resume.future;
    };
    final releasing = m.releaseHeldWhileBlocked(peer);
    await checked.future;
    try {
      await m.blockContact(peer);
      await arrive('second');
    } finally {
      resume.complete();
    }

    expect(await releasing, 1);
    expect(await m.heldWhileBlocked(peer), 1);
    expect(await storage.loadMessageById(peer.hex, 'second'), isNull);
    await m.unblockContact(peer);
    expect(await m.releaseHeldWhileBlocked(peer), 1);
    expect(await storage.loadMessageById(peer.hex, 'second'), isNotNull);
  });

  test('closing the service joins a held-queue read already in progress', () async {
    await arrive('first');
    await m.unblockContact(peer);
    final loaded = Completer<void>();
    final resume = Completer<void>();
    storage.afterHeldRead = () async {
      storage.afterHeldRead = null;
      loaded.complete();
      await resume.future;
    };
    final releasing = m.releaseHeldWhileBlocked(peer);
    await loaded.future;
    var stopped = false;
    final closing = m.dispose().then((_) => stopped = true);
    await Future<void>.delayed(Duration.zero);
    try {
      expect(stopped, isFalse);
    } finally {
      resume.complete();
    }
    expect(await releasing, 0);
    await closing;
    expect(await storage.loadMessageById(peer.hex, 'first'), isNull);
  });

  test('Show keeps a held copy if replay fails', () async {
    await m.unblockContact(peer);
    await storage.storeFile(
      'held-while-blocked:${peer.hex}',
      Uint8List.fromList(
        utf8.encode(jsonEncode([
          {'i': 'broken', 'w': base64Encode([0xff])},
        ])),
      ),
      name: 'held-while-blocked',
    );
    expect(await m.releaseHeldWhileBlocked(peer), 0);
    expect(await m.heldWhileBlocked(peer), 1);
  });

  test('not shown while still blocked, even if asked', () async {
    await arrive('m1');
    expect(await m.releaseHeldWhileBlocked(peer), 0);
    expect(await storage.loadMessageById(peer.hex, 'm1'), isNull);
  });

  Widget heldBanner() => ProviderScope(
    overrides: [messagingServiceProvider.overrideWithValue(m)],
    child: MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppL10n.localizationsDelegates,
      supportedLocales: AppL10n.supportedLocales,
      home: Scaffold(body: HeldWhileBlockedBanner(peer: peer)),
    ),
  );

  testWidgets('an unreadable queue exposes a retry without losing the choice', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await arrive('m1');
      await m.unblockContact(peer);
      storage.failHeldRead = true;
    });
    await tester.pumpWidget(heldBanner());
    await tester.pump();

    expect(find.textContaining('Held file read refused'), findsOneWidget);
    expect(find.byKey(const ValueKey('held-show')), findsNothing);
    storage.failHeldRead = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('held-show')), findsOneWidget);
  });

  testWidgets('the chat offers to show them, and shows them', (tester) async {
    await tester.runAsync(() async {
      await arrive('m1');
      await m.unblockContact(peer);
    });
    await tester.pumpWidget(heldBanner());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('held-while-blocked')), findsOneWidget,
        reason: 'the choice was never offered');
    await tester.runAsync(
      () => tester.tap(find.byKey(const ValueKey('held-show'))),
    );
    final visible = find.byKey(const ValueKey('held-while-blocked'));
    for (var turn = 0; turn < 100 && visible.evaluate().isNotEmpty; turn++) {
      // The service was started outside the widget's fake clock. Alternate
      // its storage/ingress work with the widget's own stream and frame work.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.runAsync(() async {
      expect(await storage.loadMessageById(peer.hex, 'm1'), isNotNull);
      expect(await storage.loadFile('held-while-blocked:${peer.hex}'), isNull);
    });
    expect(visible, findsNothing);
  });
}
