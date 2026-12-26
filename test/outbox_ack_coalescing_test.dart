import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/kv_log_store.dart';
import 'package:xveil/data/transport/loopback_transport.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/call_signal.dart';
import 'package:xveil/state/messaging.dart';

class _AckStore extends SyncWrappedAsyncKvLogStore {
  _AckStore(this.raw) : super(raw);
  final FakeKvLogStore raw;
  final retirements = <List<KvLogOp>>[];
  bool refuse = false, uncertain = false, hold = false;
  bool closed = false;
  final entered = Completer<void>(), release = Completer<void>();

  @override
  Future<int> commit(List<KvLogOp> ops) async {
    if (ops.whereType<DeleteOp>().any((op) => op.namespace == Ns.outboxIndex)) {
      retirements.add(ops);
      if (hold) {
        hold = false;
        entered.complete();
        await release.future;
      }
      if (closed) throw StateError('container closed before ACK commit');
      if (refuse) {
        refuse = false;
        throw StateError('refused before commit');
      }
      final result = await super.commit(ops);
      if (uncertain) {
        uncertain = false;
        throw StateError('reply lost after commit');
      }
      return result;
    }
    return super.commit(ops);
  }

  @override
  Future<void> close() async {
    closed = true;
    await super.close();
  }
}

void main() {
  late _AckStore backing;
  late HiddenVolumeStorage storage;

  setUp(() async {
    backing = _AckStore(FakeKvLogStore());
    storage = HiddenVolumeStorage.async(
      ({required password, required create}) async => backing,
    );
    await storage.open(password: 'fixture', createIfMissing: true);
  });
  tearDown(() async {
    if (!backing.release.isCompleted) backing.release.complete();
    await storage.close();
  });

  Future<void> put(String id, {String peer = 'peer'}) =>
      storage.enqueueOutboxFrame(id, peer, Uint8List.fromList(utf8.encode(id)));
  Future<Set<String>> pending() async =>
      (await storage.pendingOutboxFrames()).map((f) => f.frameId).toSet();

  test('group sync follows the last pending update or chunk only', () async {
    final group = NodeId.fromHex('12' * 32);
    final other = NodeId.fromHex('34' * 32);
    final update = 'grp:${group.hex}:snapshot:peer';
    final chunk = 'grpc:grp:${group.hex}:transfer:peer:1';
    await put('gcall:${group.hex}:room:leave');
    await put('grp:${other.hex}:snapshot:peer');
    expect(await storage.hasPendingGroupSync(group), isFalse);
    await put(update);
    expect(await storage.hasPendingGroupSync(group), isTrue);
    await put(chunk);
    await storage.ackOutboxFrame(update, fromPeerHex: 'peer');
    expect(await storage.hasPendingGroupSync(group), isTrue);
    await storage.ackOutboxFrame(chunk, fromPeerHex: 'peer');
    expect(await storage.hasPendingGroupSync(group), isFalse);
    expect(await storage.hasPendingGroupSync(other), isTrue);
  });

  for (final failure in ['refused', 'uncertain', 'none']) {
    test('a cancellation ACK retires its offer in the same commit ($failure)',
        () async {
      Future<String> call(String peer, String id, CallSignalType type) async {
        final fid = 'call:$id:${type.name}:$peer';
        final signal = CallSignal(callId: id, type: type);
        await storage.enqueueOutboxFrame(
          fid,
          peer,
          WireEnvelope.callSignal(signal.encode()).withFrameId(fid).encode(),
        );
        return fid;
      }

      final offer = await call('peer', 'canceled', CallSignalType.offer);
      final otherPeer = await call('other', 'canceled', CallSignalType.offer);
      final otherCall = await call('peer', 'different', CallSignalType.offer);
      final cancel = await call('peer', 'canceled', CallSignalType.cancel);
      // An ACK from another recipient cannot retire either half.
      await storage.ackOutboxFrame(cancel, fromPeerHex: 'other');
      expect(await pending(), {offer, otherPeer, otherCall, cancel});

      backing.refuse = failure == 'refused';
      backing.uncertain = failure == 'uncertain';
      final ack = storage.ackOutboxFrame(cancel, fromPeerHex: 'peer');
      if (failure == 'none') {
        await ack;
      } else {
        await expectLater(ack, throwsStateError);
      }
      final deletes = backing.retirements.single.whereType<DeleteOp>();
      expect(deletes.where((op) => op.namespace == Ns.outboxIndex), hasLength(2));

      final reopened = HiddenVolumeStorage(
        ({required password, required create}) => backing.raw,
      );
      expect(await reopened.open(password: 'fixture'), isTrue);
      addTearDown(reopened.close);
      expect((await reopened.pendingOutboxFrames()).map((f) => f.frameId).toSet(), {
        otherPeer,
        otherCall,
        if (failure == 'refused') ...[offer, cancel],
      });
    });
  }

  for (final batch in [false, true]) {
    test('close drains admitted outbox ACKs (batch=$batch)', () async {
      for (final id in ['first', 'queued', 'coalesced', 'late']) {
        await put(id);
      }
      Future<void> ack(String id) async {
        if (batch) {
          expect(await storage.ackOutboxFrames([id], fromPeerHex: 'peer'), [
            id,
          ]);
        } else {
          await storage.ackOutboxFrame(id, fromPeerHex: 'peer');
        }
      }

      backing.hold = true;
      final first = ack('first');
      await backing.entered.future;
      final queued = ack('queued');
      final coalesced = ack('coalesced');
      final closing = storage.close();
      final late = ack(
        'late',
      ).then<Object?>((_) => null, onError: (Object error) => error);
      final accepted = Future.wait([
        first,
        queued,
        coalesced,
      ]).then<Object?>((_) => null, onError: (Object error) => error);
      await pumpEventQueue();
      final closedBeforeCommit = backing.closed;
      backing.release.complete();
      final failure = await accepted;
      final refused = await late;
      await closing;
      expect(closedBeforeCommit, isFalse, reason: 'close ran before the ACK');
      expect(failure, isNull);
      expect(refused, isA<StateError>());

      storage = HiddenVolumeStorage(
        ({required password, required create}) => backing.raw,
      );
      expect(await storage.open(password: 'fixture'), isTrue);
      expect(await pending(), {'late'});
    });
  }

  test(
    'a refused background ACK leaves the frame available for retry',
    () async {
      await put('queued');
      final link = LoopbackTransport();
      final service = MessagingService(link, storage);
      addTearDown(link.dispose);
      addTearDown(service.dispose);

      final uncaught = <Object>[];
      backing.refuse = true;
      await runZonedGuarded(() async {
        service.debugRetireOutboxFrame('peer', 'queued');
        await pumpEventQueue();
      }, (error, _) => uncaught.add(error));
      expect(backing.retirements, hasLength(1));
      expect(await pending(), {'queued'});
      expect(uncaught, isEmpty);

      service.debugRetireOutboxFrame('peer', 'queued');
      await pumpEventQueue();
      expect(await pending(), isEmpty);
    },
  );

  for (final uncertain in [false, true]) {
    test(
      'single ACK reloads durable state after failure ($uncertain)',
      () async {
        await put('acknowledged');
        await put('keep', peer: 'other');
        backing.uncertain = uncertain;
        backing.refuse = !uncertain;
        await expectLater(
          storage.ackOutboxFrame('acknowledged', fromPeerHex: 'peer'),
          throwsStateError,
        );
        final reopened = HiddenVolumeStorage(
          ({required password, required create}) => backing.raw,
        );
        await reopened.open(password: 'fixture', createIfMissing: false);
        final durable = (await reopened.pendingOutboxFrames())
            .map((f) => f.frameId)
            .toSet();
        expect(durable, uncertain ? {'keep'} : {'acknowledged', 'keep'});
        expect(await pending(), durable);
        if (!uncertain) {
          await storage.ackOutboxFrame('acknowledged', fromPeerHex: 'peer');
          expect(await pending(), {'keep'});
        }
      },
    );
  }

  test('adjacent ACKs share one bounded atomic retirement', () async {
    for (var i = 0; i < 64; i++) {
      await put('row-$i');
    }
    await put('keep', peer: 'other');
    await Future.wait([
      for (var i = 0; i < 64; i++)
        storage.ackOutboxFrame('row-$i', fromPeerHex: 'peer'),
    ]);
    expect(await pending(), {'keep'});
    expect(backing.retirements, hasLength(1));
    expect(backing.retirements.single.whereType<DeleteOp>(), hasLength(64));
  });

  test('more than 64 adjacent ACKs split into bounded batches', () async {
    for (var i = 0; i < 129; i++) {
      await put('row-$i');
    }
    await put('keep', peer: 'other');
    await Future.wait([
      for (var i = 0; i < 129; i++)
        storage.ackOutboxFrame('row-$i', fromPeerHex: 'peer'),
    ]);
    expect(await pending(), {'keep'});
    expect(backing.retirements, hasLength(3));
    expect(backing.retirements.map((ops) => ops.whereType<DeleteOp>().length), [
      64,
      64,
      1,
    ]);
  });

  for (final uncertain in [false, true]) {
    test('coalesced ACK failure reloads all rows ($uncertain)', () async {
      await put('first');
      await put('second');
      await put('keep', peer: 'other');
      backing.uncertain = uncertain;
      backing.refuse = !uncertain;
      final first = storage.ackOutboxFrame('first', fromPeerHex: 'peer');
      final second = storage.ackOutboxFrame('second', fromPeerHex: 'peer');
      await Future.wait([
        expectLater(first, throwsStateError),
        expectLater(second, throwsStateError),
      ]);
      expect(backing.retirements, hasLength(1));
      expect(
        await pending(),
        uncertain ? {'keep'} : {'first', 'second', 'keep'},
      );
      await Future.wait([
        storage.ackOutboxFrame('first', fromPeerHex: 'peer'),
        storage.ackOutboxFrame('second', fromPeerHex: 'peer'),
      ]);
      expect(await pending(), {'keep'});
    });
  }

  test('duplicate ACKs consume one index deletion', () async {
    await put('same');
    await put('keep', peer: 'other');
    await Future.wait([
      for (var i = 0; i < 100; i++)
        storage.ackOutboxFrame('same', fromPeerHex: 'peer'),
    ]);
    expect(await pending(), {'keep'});
    expect(backing.retirements, hasLength(1));
    expect(backing.retirements.single.whereType<DeleteOp>(), hasLength(1));
  });

  test('pending read between ACKs observes its own queue position', () async {
    await put('first');
    await put('second');
    await put('keep', peer: 'other');
    final first = storage.ackOutboxFrame('first', fromPeerHex: 'peer');
    final middle = pending();
    final second = storage.ackOutboxFrame('second', fromPeerHex: 'peer');
    expect(await middle, {'second', 'keep'});
    await Future.wait([first, second]);
    expect(await pending(), {'keep'});
    expect(backing.retirements, hasLength(2));
  });

  test(
    'enqueue between ACKs is an ordering barrier even for the same id',
    () async {
      await put('reused');
      await put('keep', peer: 'other');
      final first = storage.ackOutboxFrame('reused', fromPeerHex: 'peer');
      final enqueue = put('reused');
      final second = storage.ackOutboxFrame('reused', fromPeerHex: 'peer');
      await Future.wait([first, enqueue, second]);
      expect(await pending(), {'keep'});
      expect(backing.retirements, hasLength(2));
    },
  );

  test(
    'peer change separates batches and a wrong peer cannot retire a row',
    () async {
      await put('first');
      await put('second', peer: 'other');
      final wrong = storage.ackOutboxFrame('second', fromPeerHex: 'peer');
      final first = storage.ackOutboxFrame('first', fromPeerHex: 'peer');
      final second = storage.ackOutboxFrame('second', fromPeerHex: 'other');
      await Future.wait([wrong, first, second]);
      expect(await pending(), isEmpty);
      expect(backing.retirements, hasLength(2));
    },
  );

  test(
    'ACK futures wait for durable commit and started batches are sealed',
    () async {
      await put('first');
      await put('second');
      await put('keep', peer: 'other');
      backing.hold = true;
      var firstDone = false, secondDone = false;
      final first = storage
          .ackOutboxFrame('first', fromPeerHex: 'peer')
          .then((_) => firstDone = true);
      await backing.entered.future;
      final second = storage
          .ackOutboxFrame('second', fromPeerHex: 'peer')
          .then((_) => secondDone = true);
      expect(firstDone, isFalse);
      expect(secondDone, isFalse);
      // Inspect the backing store without inserting an outbox queue barrier.
      expect(backing.raw.kvKeys(Ns.outboxIndex), hasLength(3));
      backing.release.complete();
      await Future.wait([first, second]);
      expect(await pending(), {'keep'});
      expect(backing.retirements, hasLength(2));
    },
  );
}
