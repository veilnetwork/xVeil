import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_flutter/veil_flutter.dart' as veil;
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/transport/veil_mailbox.dart';
import 'package:xveil/data/transport/veil_mailbox_network.dart';
import 'package:xveil/state/mailbox_orchestrator.dart';

Uint8List id(int i) => Uint8List.fromList(List.filled(32, i));
final a = NodeId(id(11));
final b = NodeId(id(12));
final me = NodeId(id(21));

Uint8List response(List<(int, List<int>)> entries) {
  final count = Uint8List(2)..buffer.asByteData().setUint16(0, entries.length);
  final out = BytesBuilder()..add(count);
  for (final (number, payload) in entries) {
    final header = Uint8List(76);
    header.setRange(0, 32, id(41));
    header.setRange(32, 64, id(number));
    header.buffer.asByteData().setUint32(72, payload.length);
    out
      ..add(header)
      ..add(payload);
  }
  return out.toBytes();
}

Uint8List slice(Uint8List cid, List<int> payload) {
  final header = Uint8List(44)..setRange(0, 32, cid);
  header.buffer.asByteData()
    ..setUint32(36, payload.length)
    ..setUint32(40, payload.length);
  return Uint8List.fromList([...header, ...payload]);
}

class FakeClient implements veil.VeilClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeApp implements veil.AppHandle {
  final incoming = StreamController<veil.IncomingMessage>.broadcast(sync: true);
  late FutureOr<void> Function(int relay, int endpoint, Uint8List request)
  onSend;

  @override
  Uint8List get appId => id(99);

  @override
  Stream<veil.IncomingMessage> messages() => incoming.stream;

  void reply(int source, Uint8List bytes) => incoming.add(
    veil.IncomingMessage(
      srcNodeId: id(source),
      srcAppId: id(90),
      data: bytes,
      provenance: veil.SenderProvenance.signed,
    ),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #sendAnonymousAuthenticatedWithReply ||
        invocation.memberName == #sendAnonymousAuthenticated) {
      final args = invocation.namedArguments;
      return Future<void>.sync(
        () => onSend(
          (args[#dstNodeId] as Uint8List).first,
          args[#dstEndpointId] as int,
          args[#data] as Uint8List,
        ),
      );
    }
    return super.noSuchMethod(invocation);
  }
}

VeilNetworkMailboxRelay makeRelay(
  FakeApp app, {
  Duration fetchTimeout = const Duration(seconds: 1),
}) => VeilNetworkMailboxRelay(
  client: FakeClient(),
  fetchApp: app,
  srcApp: app,
  replyEndpointId: 7,
  fetchTimeout: fetchTimeout,
);

void main() {
  test('FETCH accepts a reply delivered before send returns', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    app.onSend = (origin, endpoint, _) {
      expect(endpoint, kMailboxFetchEndpointId);
      if (origin == 12) throw StateError('relay send failed');
      app.reply(
        origin,
        response([
          (30, [7]),
        ]),
      );
    };
    final delivered = await makeRelay(
      app,
    ).fetch(me: me, authCookie: Uint8List(0), knownRelays: [a, b]);
    expect(delivered.single.blob, [7]);
  });

  test('a malformed replica leaves the healthy reply available', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    final relay = makeRelay(app);
    app.onSend = (origin, endpoint, _) {
      expect(endpoint, kMailboxFetchEndpointId);
      app.reply(
        origin,
        origin == 11
            ? response([
                (30, [7]),
              ])
            : Uint8List(1),
      );
    };
    final delivered = await relay.fetch(
      me: me,
      authCookie: Uint8List(0),
      knownRelays: [a, b],
    );
    expect(delivered.single.blob, [7]);
  });

  test('an empty reply leaves time for a pending submission', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    app.onSend = (origin, _, _) async {
      if (origin == 11) {
        app.reply(origin, response([]));
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 850));
      app.reply(
        origin,
        response([
          (30, [7]),
        ]),
      );
    };
    final relay = makeRelay(app, fetchTimeout: const Duration(seconds: 3));
    final delivered = await relay.fetch(
      me: me,
      authCookie: Uint8List(0),
      knownRelays: [a, b],
    );
    expect(delivered.single.blob, [7]);
  });

  test(
    'FETCH returns the healthy reply while another submission waits',
    () async {
      final app = FakeApp();
      addTearDown(app.incoming.close);
      final gate = Completer<void>();
      final healthyReply = Completer<void>();
      final relay = makeRelay(app);
      app.onSend = (origin, endpoint, _) async {
        expect(endpoint, kMailboxFetchEndpointId);
        if (origin == 11) {
          app.reply(
            origin,
            response([
              (30, [7]),
            ]),
          );
          healthyReply.complete();
          return;
        }
        await gate.future;
        app.reply(origin, response([]));
      };
      final pending = relay.fetch(
        me: me,
        authCookie: Uint8List(0),
        knownRelays: [a, b],
      );
      try {
        await healthyReply.future;
        final delivered = await pending.timeout(
          const Duration(milliseconds: 1100),
        );
        expect(delivered.single.blob, [7]);
        expect(gate.isCompleted, isFalse);
      } finally {
        gate.complete();
      }
    },
  );

  test('failed slice walks leave room for other announcements', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    final relay = makeRelay(app);
    final requested = <int>[];
    app.onSend = (origin, endpoint, request) {
      if (endpoint == kMailboxFetchEndpointId) {
        app.reply(origin, response([(30, []), (31, []), (32, [])]));
      } else {
        expect(endpoint, kMailboxSliceEndpointId);
        requested.add(request.first);
        app.reply(
          origin,
          slice(
            Uint8List.sublistView(request, 0, 32),
            request.first == 32 ? [9] : [],
          ),
        );
      }
    };
    final first = await relay.fetch(
      me: me,
      authCookie: Uint8List(0),
      knownRelays: [a],
    );
    expect(first, isEmpty);
    final second = await relay.fetch(
      me: me,
      authCookie: Uint8List(0),
      knownRelays: [a],
    );
    expect(second.single.blob, [9]);
    expect(requested, [30, 31, 32]);
  });

  test('an inline message is yielded before a stalled slice walk', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    final relay = makeRelay(app);
    final sliceAsked = Completer<void>();
    app.onSend = (origin, endpoint, _) {
      if (endpoint == kMailboxFetchEndpointId) {
        app.reply(
          origin,
          response([
            (30, [7]),
            (31, []),
          ]),
        );
      } else {
        expect(endpoint, kMailboxSliceEndpointId);
        sliceAsked.complete();
      }
    };
    final ready = Completer<void>();
    final done = relay
        .fetchBatches(me: me, knownRelays: [a], skip: [], neverCollect: {})
        .forEach((batch) {
          expect(batch.blobs.single.blob, [7]);
          ready.complete();
        });
    try {
      await ready.future.timeout(const Duration(seconds: 1));
      await sliceAsked.future.timeout(const Duration(seconds: 1));
    } finally {
      if (sliceAsked.isCompleted) app.reply(11, slice(id(31), []));
      await done;
    }
  });

  test('an invalid inline copy leaves the announced copy eligible', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    final crypto = LoopbackMailboxCrypto(senderForOpen: b);
    final sealed = await crypto.seal(
      recipient: me,
      appId: id(39),
      endpointId: 7,
      data: Uint8List.fromList([8, 9]),
    );
    var acknowledged = false;
    app.onSend = (origin, endpoint, _) {
      switch (endpoint) {
        case kMailboxFetchEndpointId:
          app.reply(
            origin,
            response(
              acknowledged
                  ? []
                  : [
                      (30, origin == 11 ? [0] : []),
                    ],
            ),
          );
        case kMailboxSliceEndpointId:
          app.reply(origin, slice(id(30), sealed));
        case kMailboxAckEndpointId:
          acknowledged = true;
      }
    };
    final drain = MailboxOrchestrator(crypto, makeRelay(app));
    final messages = await drain.drain(
      me: me,
      authCookie: Uint8List(0),
      ourCertVersion: 1,
      alreadyHave: (_) async => false,
      knownRelays: [a, b],
    );
    expect(messages.single.data, [8, 9]);
    expect(acknowledged, isTrue);
  });

  test('a pending ACK leaves the next message available immediately', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    final ackEntered = Completer<void>();
    final releaseAck = Completer<void>();
    final crypto = LoopbackMailboxCrypto(senderForOpen: b);
    Future<Uint8List> seal(int value) => crypto.seal(
      recipient: me, appId: id(39), endpointId: 7,
      data: Uint8List.fromList([value]),
    );
    final first = await seal(1);
    final second = await seal(2);
    var fetches = 0;
    app.onSend = (_, endpoint, request) async {
      switch (endpoint) {
        case kMailboxFetchEndpointId:
          app.reply(11, response(fetches++ == 0 ? [(30, first), (31, second)] : []));
        case kMailboxAckEndpointId:
          if (request.first == 30) {
            ackEntered.complete();
            await releaseAck.future;
          }
      }
    };
    final delivered = <int>[];
    final result = MailboxOrchestrator(crypto, makeRelay(app)).drain(
      me: me, authCookie: Uint8List(0), ourCertVersion: 1,
      alreadyHave: (_) async => false, knownRelays: [a],
      onMessage: (message) async {
        delivered.add(message.data.single);
        return true;
      },
    );
    try {
      await ackEntered.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(delivered, [1, 2]);
    } finally {
      releaseAck.complete();
      await result.timeout(const Duration(seconds: 3));
    }
    expect(delivered, [1, 2]);
  });

  test('cancelling a drain interrupts the active slice and starts no more', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    final sliceEntered = Completer<void>();
    final releaseSlice = Completer<void>();
    final finishedSlice = Completer<void>();
    final offsets = <int>[];
    app.onSend = (_, endpoint, request) async {
      switch (endpoint) {
        case kMailboxFetchEndpointId:
          app.reply(11, response([(30, [])]));
        case kMailboxSliceEndpointId:
          final offset = ByteData.sublistView(request).getUint32(32);
          offsets.add(offset);
          if (offset == 0) {
            sliceEntered.complete();
            await releaseSlice.future;
          }
          final body = Uint8List(45)..setRange(0, 32, id(30));
          ByteData.sublistView(body)
            ..setUint32(32, offset)
            ..setUint32(36, 3)
            ..setUint32(40, 1);
          app.reply(11, body);
          if (offset == 0) finishedSlice.complete();
      }
    };
    var keepGoing = true;
    final cancelled = Completer<void>();
    final result = MailboxOrchestrator(
      LoopbackMailboxCrypto(senderForOpen: b), makeRelay(app),
    ).drain(
      me: me, authCookie: Uint8List(0), ourCertVersion: 1,
      alreadyHave: (_) async => false, knownRelays: [a],
      shouldContinue: () => keepGoing,
      cancelled: cancelled.future,
    );
    try {
      await sliceEntered.future.timeout(const Duration(seconds: 2));
      keepGoing = false;
      cancelled.complete();
      expect(await result.timeout(const Duration(milliseconds: 500)), isEmpty);
      expect(offsets, [0]);
    } finally {
      releaseSlice.complete();
      await finishedSlice.future;
    }
  });

  test('a healthy delayed relay can return its only copy during the reply window', () async {
    final app = FakeApp();
    addTearDown(app.incoming.close);
    final crypto = LoopbackMailboxCrypto(senderForOpen: b);
    Future<Uint8List> seal(int value) => crypto.seal(
      recipient: me, appId: id(39), endpointId: 7,
      data: Uint8List.fromList([value]),
    );
    final fast = [for (var index = 1; index <= 3; index++) await seal(index)];
    final later = await seal(9);
    final delayed = <Future<void>>[];
    var fastFetches = 0;
    var lateReplies = 0;
    final delivered = <int>[];
    app.onSend = (origin, endpoint, _) {
      if (endpoint != kMailboxFetchEndpointId) return;
      if (origin == 11) {
        final index = fastFetches++;
        app.reply(origin, response(index < fast.length
            ? [(30 + index, fast[index])] : []));
      } else {
        delayed.add(Future<void>.delayed(const Duration(milliseconds: 820), () {
          lateReplies++;
          app.reply(origin, response([(44, later)]));
        }));
      }
    };
    final relay = makeRelay(app, fetchTimeout: const Duration(seconds: 3));
    try {
      await MailboxOrchestrator(crypto, relay).drain(
        me: me, authCookie: Uint8List(0), ourCertVersion: 1,
        alreadyHave: (_) async => false, knownRelays: [a, b],
        shouldContinue: () => delivered.length < 2,
        onMessage: (message) async {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          delivered.add(message.data.single);
          return true;
        },
      ).timeout(const Duration(seconds: 8));
    } finally {
      await Future.wait(delayed);
    }
    expect(delivered, [1, 9]);
    expect(lateReplies, 1);
  });


  test('a delayed ACK does not block ACKs to healthy replicas', () {
    fakeAsync((clock) {
      final app = FakeApp();
      final relay = makeRelay(app);
      final gate = Completer<void>();
      final contacted = <int>[];
      app.onSend = (origin, endpoint, _) async {
        expect(endpoint, kMailboxAckEndpointId);
        contacted.add(origin);
        if (origin == 11) await gate.future;
      };
      var finished = false;
      relay
          .ack(
            me: me,
            contentId: id(30),
            authCookie: Uint8List(0),
            knownRelays: [a, b],
          )
          .then((_) => finished = true);
      clock.elapse(const Duration(seconds: 15));
      expect(contacted, [11, 12]);
      expect(finished, isTrue);
      gate.complete();
      clock.flushMicrotasks();
      expect(contacted, [11, 12]);
      expect(finished, isTrue);
      unawaited(app.incoming.close());
      clock.flushMicrotasks();
    });
  });
}
