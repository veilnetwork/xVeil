import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/loopback_transport.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/messaging.dart';

NodeId _id(int n) => NodeId(Uint8List(32)..fillRange(0, 32, n));

class _Sink extends LoopbackTransport {
  _Sink() : super(localNodeId: _id(1));
  @override
  Future<void> send(
    NodeId dst,
    Uint8List payload, {
    bool anonymous = false,
  }) async {}
}

class _Observed extends MessagingService {
  _Observed(super.transport, super.storage, {super.now, super.retryNow});
  Future<int>? automaticTrim;
  @override
  Future<int> dropReplicationBacklogFor(NodeId peer) =>
      automaticTrim = super.dropReplicationBacklogFor(peer);
}

void main() {
  late HiddenVolumeStorage storage;
  late _Sink link;
  late _Observed messaging;
  final peer = _id(2), other = _id(3);
  setUp(() async {
    final raw = FakeKvLogStore();
    storage = HiddenVolumeStorage(
      ({required password, required create}) => raw,
    );
    await storage.open(password: 'fixture');
    for (final p in [peer, other]) {
      await storage.upsertContact(
        Contact(nodeId: p, status: ContactStatus.accepted),
      );
    }
    link = _Sink();
    messaging = _Observed(link, storage);
    await Future.wait([
      for (var i = 0; i < 256; i++)
        storage.enqueueOutboxFrame(
          'grp:held-$i',
          peer.hex,
          WireEnvelope.groupEntry('held-$i').encode(),
        ),
    ]);
  });
  tearDown(() async {
    if (messaging.automaticTrim != null) await messaging.automaticTrim;
    await messaging.dispose();
    await storage.close();
    await link.dispose();
  });

  Future<List<String>> ids([NodeId? p]) async =>
      (await storage.pendingOutboxFrames())
          .where((f) => p == null || f.peerHex == p.hex)
          .map((f) => f.frameId)
          .toList();
  Future<void> pressure() async {
    await messaging.sendGroupSnapshot(peer, 'ab' * 32, 'declined-new-copy');
    // Observe the policy's background work, not merely the immediate queue
    // length before asynchronous retirements have had a chance to commit.
    if (messaging.automaticTrim != null) await messaging.automaticTrim;
    await storage.pendingOutboxFrames();
  }

  test('cap refuses admission without deleting fresh durable state', () async {
    final before = await ids(peer);
    await pressure();
    expect(await ids(peer), unorderedEquals(before));
    expect(messaging.automaticTrim, isNull);
    await messaging.dispose();
    await storage.close();
    expect(await storage.open(password: 'fixture'), isTrue);
    expect(await ids(peer), unorderedEquals(before));
  });

  test('required first snapshot reports refusal and retries after drain', () async {
    final before = await ids(peer);
    await expectLater(messaging.sendGroupSnapshot(peer, 'ab' * 32, 'first-snapshot',
      awaitInitialSend: false, requireEnqueue: true), throwsStateError);
    expect(await ids(peer), unorderedEquals(before));
    messaging.debugRetireOutboxFrame(peer.hex, before.first);
    await pumpEventQueue();
    await messaging.sendGroupSnapshot(peer, 'ab' * 32, 'first-snapshot',
      awaitInitialSend: false, requireEnqueue: true);
    expect(await ids(peer), hasLength(256));
    expect((await ids(peer)).where((id) => !before.contains(id)), hasLength(1));
  });

  test(
    'one full peer does not discard its frames or stop another peer',
    () async {
      final before = await ids(peer);
      await storage.enqueueOutboxFrame(
        'event',
        other.hex,
        Uint8List.fromList([1]),
      );
      await pressure();
      await messaging.sendGroupSnapshot(other, 'ab' * 32, 'accepted-new-copy');
      expect(await ids(peer), unorderedEquals(before));
      expect(await ids(other), hasLength(2));
      expect(await ids(other), contains('event'));
    },
  );

  test('real ACK retirement reopens admission below the same cap', () async {
    await pressure();
    expect(await ids(peer), hasLength(256));
    for (final id in (await ids(peer)).take(20)) {
      messaging.debugRetireOutboxFrame(peer.hex, id);
    }
    await pumpEventQueue();
    expect(await ids(peer), hasLength(236));
    await messaging.sendGroupSnapshot(peer, 'ab' * 32, 'after-drain');
    expect(await ids(peer), hasLength(237));
  });
  test('group and document state age follows elapsed time, including chunks',
      () async {
    await messaging.dispose();
    var wall = DateTime.now();
    var elapsed = wall;
    messaging = _Observed(
      link,
      storage,
      now: () => wall,
      retryNow: () => elapsed,
    );
    final group = 'ab' * 32;
    final doc = 'cd' * 32;
    final large = 'x' * 12000;
    Future<void> queue() async {
      await messaging.sendGroupSnapshot(other, group, 'small',
          awaitInitialSend: false);
      await messaging.sendGroupSnapshot(other, group, large,
          awaitInitialSend: false);
      await messaging.sendCloudDocumentFrame(other, doc, large,
          awaitInitialSend: false);
    }

    await queue();
    final original = await ids(other);
    expect(original.any((id) => id.startsWith('grp:')), isTrue);
    expect(original.any((id) => id.startsWith('grpc:')), isTrue);
    expect(original.any((id) => id.startsWith('docc:')), isTrue);
    // First flush is after a ten-year jump; durable storage still has
    // the dates from admission, but all the new and restored rows are live.
    wall = wall.add(const Duration(days: 3650));
    await messaging.debugFlushOutboxFrames();
    await pumpEventQueue();
    expect(await ids(other), unorderedEquals(original));
    expect(await ids(peer), hasLength(256));

    elapsed = elapsed.add(const Duration(hours: 5));
    await queue(); // same transfer IDs cannot renew their lifetime
    wall = wall.subtract(const Duration(days: 7300));
    await messaging.debugFlushOutboxFrames();
    await pumpEventQueue();
    expect(await ids(other), unorderedEquals(original));

    await storage.enqueueOutboxFrame(
      'ordinary-event', other.hex, Uint8List.fromList([1, 2, 3]));
    elapsed = elapsed.add(const Duration(hours: 1, minutes: 1));
    await messaging.debugFlushOutboxFrames();
    await pumpEventQueue();
    expect(await ids(other), ['ordinary-event']);
    expect(await ids(peer), isEmpty);
  });

  test('future restored state is retained for at most the normal elapsed age',
      () async {
    await messaging.dispose();
    final wall = DateTime.now().subtract(const Duration(days: 3650));
    var elapsed = DateTime.now();
    messaging = _Observed(
      link,
      storage,
      now: () => wall,
      retryNow: () => elapsed,
    );
    await messaging.debugFlushOutboxFrames();
    await pumpEventQueue();
    expect(await ids(peer), hasLength(256));
    elapsed = elapsed.add(const Duration(hours: 6, minutes: 1));
    await messaging.debugFlushOutboxFrames();
    await pumpEventQueue();
    expect(await ids(peer), isEmpty);
  });

  test(
    'existing six-hour state expiry still leaves ordinary events intact',
    () async {
      await storage.enqueueOutboxFrame(
        'ordinary-event',
        peer.hex,
        Uint8List.fromList([1, 2, 3]),
      );
      await messaging.dispose();
      final clock = DateTime.now().add(const Duration(hours: 7));
      messaging = _Observed(link, storage, now: () => clock);
      await messaging.debugFlushOutboxFrames();
      await pumpEventQueue();
      expect(await ids(peer), ['ordinary-event']);
    },
  );
}
