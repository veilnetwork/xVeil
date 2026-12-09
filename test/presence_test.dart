import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/message_batch_store.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/chat.dart';
import 'dart:convert';
import 'package:xveil/state/messaging.dart';

import 'support/clock_stand_cases.dart';

NodeId _id(int s) => NodeId(Uint8List.fromList(List.filled(32, s)));

class _Capture implements VeilTransport {
  _Capture(this._me);
  final NodeId _me;
  final _in = StreamController<InboundMessage>.broadcast();
  final sent = <(NodeId, WireKind, String)>[];
  Future<void> Function(NodeId)? beforeSend;
  void Function()? afterSend;

  @override
  Future<NodeId> nodeId() async => _me;
  @override
  Stream<InboundMessage> messages() => _in.stream;
  @override
  Future<void> send(NodeId dst, Uint8List payload, {bool anonymous = false}) async {
    await beforeSend?.call(dst);
    final env = WireEnvelope.decode(payload);
    sent.add((dst, env.kind, env.body));
    afterSend?.call();
  }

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

Future<MessagingService> _service(
  _Capture t, [
  HiddenVolumeStorage? into,
  DateTime Function()? now,
]) async {
  final store = FakeKvLogStore();
  final storage = into ??
      HiddenVolumeStorage(({required password, required bool create}) => store);
  if (into == null) await storage.open(password: 'pw', createIfMissing: true);
  return MessagingService(t, storage, now: now)..start();
}

Future<HiddenVolumeStorage> _storage() async {
  final store = FakeKvLogStore();
  final s = HiddenVolumeStorage(
    ({required password, required bool create}) => store,
  );
  await s.open(password: 'pw', createIfMissing: true);
  return s;
}

Future<void> _hold(
  HiddenVolumeStorage s,
  NodeId peer,
  String id, {
  DateTime? at,
}) async {
  await s.upsertContact(Contact(nodeId: peer, status: ContactStatus.accepted));
  await s.appendMessage(
    Message(
      id: id,
      conversationId: peer.hex,
      direction: MessageDirection.incoming,
      body: 'text of $id',
      timestamp: at ?? DateTime.now(),
      status: MessageStatus.delivered,
    ),
  );
}

class _ProjectionCountingStorage extends HiddenVolumeStorage {
  _ProjectionCountingStorage() : super.fromStore(FakeKvLogStore());
  int displayRows = 0, rawRows = 0;

  @override
  Future<List<Message>> loadMessages(
    String conversationId, {
    int? limit,
  }) async {
    final rows = await super.loadMessages(conversationId, limit: limit);
    displayRows += rows.length;
    return rows;
  }

  @override
  Future<List<Message>> loadMessageRows(String conversationId) async {
    final rows = await super.loadMessageRows(conversationId);
    rawRows += rows.length;
    return rows;
  }
}

class _HeldErasureCursorStorage extends HiddenVolumeStorage {
  _HeldErasureCursorStorage(super.opener);

  final read = Completer<void>();
  final release = Completer<void>();
  String? heldKey;

  @override
  Future<String?> getSetting(String key) async {
    final value = await super.getSetting(key);
    if (heldKey == key) {
      heldKey = null;
      read.complete();
      await release.future;
    }
    return value;
  }
}

void main() {
  // A device away for over a day no longer gets new frames dialled live; the
  // owner's decision (2026-09-27) is that a device coming online says so to
  // its siblings, and they react — so it is not left waiting for a probe.
  final identity = _id(0x90);
  final sibling = _id(0x92);

  test('a device that comes online tells my other devices', () async {
    final t = _Capture(_id(0x91));
    final m = await _service(t);
    addTearDown(m.dispose);
    m.myOtherDevices = () async => [sibling];

    await m.reconcileOnConnect();
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(
      t.sent.where((e) => e.$2 == WireKind.presence).map((e) => e.$1),
      [sibling],
    );
  });

  for (final offset in clockStandOffsets) {
    test(
      'presence announcement window follows elapsed time at ${offset}s',
      () async {
        final t = _Capture(_id(0x91));
        final storage = await _storage();
        final base = DateTime.now();
        var wall = base;
        var elapsed = base;
        final m = MessagingService(
          t,
          storage,
          now: () => wall,
          retryNow: () => elapsed,
        )..start();
        addTearDown(storage.close);
        addTearDown(t.dispose);
        addTearDown(m.dispose);
        m.myOtherDevices = () async => [sibling];
        int sent() => t.sent.where((e) => e.$2 == WireKind.presence).length;
        await m.announcePresence();
        expect(sent(), 1);
        elapsed = base.add(const Duration(seconds: 29));
        wall = elapsed.add(Duration(seconds: offset));
        await m.announcePresence();
        expect(sent(), 1);
        elapsed = base.add(const Duration(seconds: 30));
        wall = elapsed.subtract(Duration(seconds: offset));
        await m.announcePresence();
        expect(sent(), 2);
      },
    );
  }

  test('simultaneous announcements use one send window', () async {
    final t = _Capture(_id(0x91));
    final m = await _service(t);
    addTearDown(m.dispose);
    m.myOtherDevices = () async => [sibling];
    final release = Completer<void>();
    t.beforeSend = (_) => release.future;

    final first = m.announcePresence();
    final second = m.announcePresence();
    release.complete();
    await Future.wait([first, second]);
    expect(t.sent.where((e) => e.$2 == WireKind.presence), hasLength(1));
  });

  test(
    'closing suppresses an announcement whose device lookup returns late',
    () async {
      final t = _Capture(_id(0x91));
      final storage = await _storage();
      final m = MessagingService(t, storage);
      addTearDown(storage.close);
      addTearDown(t.dispose);
      addTearDown(m.dispose);
      final lookup = Completer<List<NodeId>>();
      var reads = 0;
      m.myOtherDevices = () {
        reads++;
        return lookup.future;
      };

      final first = m.announcePresence();
      final second = m.announcePresence();
      expect(reads, 1);
      await m.dispose();
      lookup.complete([sibling]);
      await Future.wait([first, second]);
      expect(t.sent, isEmpty);
      expect(reads, 1);
    },
  );

  test(
    'closing during presence send preparation stops transport admission',
    () async {
      final t = _Capture(_id(0x91));
      final storage = await _storage();
      final m = MessagingService(t, storage);
      addTearDown(storage.close);
      addTearDown(t.dispose);
      addTearDown(m.dispose);
      m.myOtherDevices = () async => [sibling];
      final preparing = Completer<void>();
      m.prepareDirectRoute = (_) => preparing.complete();

      final send = m.announcePresence();
      await preparing.future;
      await m.dispose();
      await send;
      expect(t.sent, isEmpty);
    },
  );

  test(
    'an erasure cursor read from the closed identity cannot advance its replacement',
    () async {
      final oldStore = FakeKvLogStore();
      final replacement = FakeKvLogStore();
      final storage = _HeldErasureCursorStorage(
        ({required password, required create}) =>
            switch (utf8.decode(password)) {
              'old' => oldStore,
              'replacement' => replacement,
              _ => throw StateError('unexpected fixture password'),
            },
      );
      final t = _Capture(_id(0x91));
      final m = MessagingService(t, storage);
      addTearDown(storage.close);
      addTearDown(t.dispose);
      addTearDown(m.dispose);
      addTearDown(() {
        if (!storage.release.isCompleted) storage.release.complete();
      });
      final cursor = 'device.erasure.round.v1:${sibling.hex}';
      await storage.open(password: 'old', createIfMissing: true);
      await storage.putSetting(cursor, '7');
      m.selfIdentityHex = () async => identity.hex;
      m.myOtherDevices = () async => [sibling];
      storage.heldKey = cursor;
      await m.deliverInbound(
        InboundMessage(
          src: identity,
          srcDevice: sibling,
          payload: WireEnvelope.presence(sibling.hex, reply: true).encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await storage.read.future;
      await m.dispose();
      await storage.close();
      await storage.open(password: 'replacement', createIfMissing: true);
      await storage.putSetting(cursor, '40');
      storage.release.complete();
      await Future<void>.delayed(Duration.zero);
      expect(await storage.getSetting(cursor), '40');
      expect(t.sent, isEmpty);
    },
  );

  test('an unreachable sibling does not delay another presence send', () async {
    final t = _Capture(_id(0x91));
    final m = await _service(t);
    addTearDown(m.dispose);
    final slow = _id(0x93);
    final release = Completer<void>();
    t.beforeSend = (device) =>
        device == slow ? release.future : Future<void>.value();
    m.myOtherDevices = () async => [slow, sibling];
    m.liveLegDeadline = const Duration(milliseconds: 50);

    await m.announcePresence();
    expect(
      [for (final e in t.sent) if (e.$2 == WireKind.presence) e.$1],
      [sibling],
    );
    release.complete();
  });

  test('a device added during an announcement is told in the next pass',
      () async {
    final t = _Capture(_id(0x91));
    final m = await _service(t);
    addTearDown(m.dispose);
    final slow = _id(0x93);
    final devices = <NodeId>[slow];
    m.myOtherDevices = () async => List<NodeId>.of(devices);
    final entered = Completer<void>();
    final release = Completer<void>();
    t.beforeSend = (device) {
      if (device == slow) {
        entered.complete();
        return release.future;
      }
      return Future<void>.value();
    };

    final first = m.announcePresence();
    await entered.future;
    devices.add(sibling);
    final afterLink = m.announcePresence();
    release.complete();
    await Future.wait([first, afterLink]);
    expect(
      [for (final e in t.sent) if (e.$2 == WireKind.presence) e.$1],
      [slow, sibling],
    );
  });

  test('a sibling that hears it answers once, at the device, not forever',
      () async {
    final t = _Capture(sibling);
    final m = await _service(t);
    addTearDown(m.dispose);
    m.selfIdentityHex = () async => identity.hex;
    m.isOwnDevice = (p) async => p == identity || p == _id(0x91);
    final device = _id(0x91);
    m.myOtherDevices = () async => [device];

    await m.deliverInbound(
      InboundMessage(
        src: identity,
        srcDevice: device,
        payload: WireEnvelope.presence(device.hex).encode(),
        provenance: SenderProvenance.signed,
      ),
    );
    await m.deliverInbound(
      InboundMessage(
        src: identity,
        srcDevice: device,
        payload: WireEnvelope.presence(device.hex, reply: true).encode(),
        provenance: SenderProvenance.signed,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final answers = [
      for (final e in t.sent)
        if (e.$2 == WireKind.presence) e,
    ];
    expect(answers, hasLength(1), reason: 'an answer was answered again');
    expect(answers.single.$1, device);
    expect(answers.single.$3, '${sibling.hex}|r');
  });

  test('a stranger saying it is online gets no answer', () async {
    final t = _Capture(sibling);
    final m = await _service(t);
    addTearDown(m.dispose);
    m.selfIdentityHex = () async => identity.hex;
    m.isOwnDevice = (p) async => false;
    await m.deliverInbound(
      InboundMessage(
        src: _id(0x55),
        srcDevice: _id(0x56),
        payload: WireEnvelope.presence(_id(0x56).hex).encode(),
        provenance: SenderProvenance.signed,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(t.sent.where((e) => e.$2 == WireKind.presence), isEmpty);
  });

  test('a claimed own-device presence gets no answer or erasure ask', () async {
    final t = _Capture(_id(0x91));
    final m = await _service(t);
    addTearDown(m.dispose);
    m.selfIdentityHex = () async => identity.hex;
    m.isOwnDevice = (p) async => p == identity || p == sibling;
    m.myOtherDevices = () async => [sibling];
    await m.deliverInbound(
      InboundMessage(
        src: identity,
        srcDevice: sibling,
        payload: WireEnvelope.presence(sibling.hex).encode(),
        provenance: SenderProvenance.claimed,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(t.sent, isEmpty);
  });

  test('named only in the body (a relayed frame), the device is still '
      'answered', () async {
    final t = _Capture(sibling);
    final m = await _service(t);
    addTearDown(m.dispose);
    final device = _id(0x91);
    m.selfIdentityHex = () async => identity.hex;
    m.isOwnDevice = (p) async => p == identity || p == device;
    m.myOtherDevices = () async => [device];
    await m.deliverInbound(
      InboundMessage(
        src: identity,
        payload: WireEnvelope.presence(device.hex).encode(),
        provenance: SenderProvenance.signed,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(
      [for (final e in t.sent) if (e.$2 == WireKind.presence) e.$1],
      [device],
      reason: 'a relayed presence was not traced to its device',
    );
  });

  group('erasures are compared between my devices', () {
    // An erase reaches my other devices as a device-log event, and one lost
    // there left the message deleted on one device and shown on the other
    // for good. Owner's decision (2026-09-27): reconcile between OWN devices,
    // never on the counterpart's word.
    final peer = _id(0x44);
    final me = _id(0x91);

    test(
      'a 100000-row comparison does not build unused UI display order',
      () async {
        final store = _ProjectionCountingStorage();
        addTearDown(store.close);
        await store.upsertContact(
          Contact(nodeId: peer, status: ContactStatus.accepted),
        );
        final base = DateTime.utc(2020);
        for (
          var start = 0;
          start < 100000;
          start += preparedMessageBatchMaxRows
        ) {
          final end = (start + preparedMessageBatchMaxRows).clamp(0, 100000);
          final rows = [
            for (var i = start; i < end; i++)
              Message(
                id: 'm$i',
                conversationId: peer.hex,
                body: 'body-$i',
                direction: MessageDirection.incoming,
                timestamp: base.add(Duration(seconds: i)),
                status: MessageStatus.delivered,
                author: peer.hex,
                seq: i + 1,
                positionVerified: true,
              ),
          ];
          expect(
            await store.appendMissingMessageBatch(
              rows,
              beforeCommit: () async {},
            ),
            List.filled(rows.length, PreparedMessageWrite.appended),
          );
        }
        final t = _Capture(me);
        final service = await _service(t, store);
        addTearDown(service.dispose);
        service.selfIdentityHex = () async => identity.hex;
        service.isOwnDevice = (p) async => p == identity || p == sibling;
        service.myOtherDevices = () async => [sibling];
        final sent = Completer<void>();
        t.afterSend = () {
          if (!sent.isCompleted &&
              t.sent.where((e) => e.$2 == WireKind.deviceGone).length == 2) {
            sent.complete();
          }
        };
        await service.deliverInbound(
          InboundMessage(
            src: identity,
            srcDevice: sibling,
            payload: WireEnvelope.presence(sibling.hex, reply: true).encode(),
            provenance: SenderProvenance.signed,
          ),
        );
        await sent.future;
        final requests = [
          for (final frame in t.sent)
            if (frame.$2 == WireKind.deviceGone) jsonDecode(frame.$3) as Map,
        ];
        expect(requests, hasLength(2));
        expect(
          requests.every(
            (request) =>
                request['q'] == peer.hex &&
                (request['k'] as List).length == 200,
          ),
          isTrue,
        );
        expect(
          {
            for (final request in requests)
              ...(request['k'] as List).cast<String>(),
          },
          {for (var i = 99600; i < 100000; i++) ownEchoKey('m$i')},
        );
        expect(
          store.displayRows,
          0,
          reason:
              'erasure pages use raw timestamp order, not UI causal-time projection',
        );
        expect(store.rawRows, 100000);
      },
    );

    test('each pass checks the newest page and advances through old pages', () {
      expect(erasureComparisonPages(round: 1, pages: 1), [0]);
      expect(
        [
          for (var round = 1; round <= 4; round++)
            erasureComparisonPages(round: round, pages: 4),
        ],
        [
          [0, 1],
          [0, 2],
          [0, 3],
          [0, 1],
        ],
      );
    });

    test('a later pass asks about conversations beyond the newest 30',
        () async {
      final myStore = await _storage();
      final base = DateTime.now().subtract(const Duration(days: 1));
      for (var i = 1; i <= 32; i++) {
        await _hold(myStore, _id(i), 'm$i', at: base.add(Duration(seconds: i)));
      }
      var clock = DateTime.now();
      final myT = _Capture(me);
      final mine = await _service(myT, myStore, () => clock);
      addTearDown(mine.dispose);
      mine.selfIdentityHex = () async => identity.hex;
      mine.isOwnDevice = (p) async => p == identity || p == sibling;
      mine.myOtherDevices = () async => [sibling];

      Future<Set<String>> ask() async {
        await mine.deliverInbound(
          InboundMessage(
            src: identity,
            srcDevice: sibling,
            payload: WireEnvelope.presence(sibling.hex, reply: true).encode(),
            provenance: SenderProvenance.signed,
          ),
        );
        for (var i = 0; i < 100; i++) {
          if (myT.sent.where((e) => e.$2 == WireKind.deviceGone).length >= 31) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final asked = {
          for (final e in myT.sent)
            if (e.$2 == WireKind.deviceGone)
              jsonDecode(e.$3)['q'] as String,
        };
        myT.sent.clear();
        return asked;
      }

      expect(await ask(), contains(_id(2).hex));
      clock = clock.add(const Duration(minutes: 11));
      expect(await ask(), contains(_id(1).hex));
    });

    test('a sibling answers with what it erased of what I still show, and I '
        'erase it too', () async {
      // The sibling: erased 'gone', still holds 'kept'.
      final sibStore = await _storage();
      await _hold(sibStore, peer, 'gone');
      await _hold(sibStore, peer, 'kept');
      await sibStore.deleteMessage(peer.hex, 'gone');
      final sibT = _Capture(sibling);
      final sib = await _service(sibT, sibStore);
      addTearDown(sib.dispose);
      sib.selfIdentityHex = () async => identity.hex;
      sib.isOwnDevice = (p) async => p == identity || p == me;
      sib.myOtherDevices = () async => [me];

      // This device: holds both.
      final myStore = await _storage();
      await _hold(myStore, peer, 'gone');
      await _hold(myStore, peer, 'kept');
      final myT = _Capture(me);
      final mine = await _service(myT, myStore);
      addTearDown(mine.dispose);
      mine.selfIdentityHex = () async => identity.hex;
      mine.isOwnDevice = (p) async => p == identity || p == sibling;
      mine.myOtherDevices = () async => [sibling];

      Future<void> carry(_Capture from, MessagingService to, NodeId dev) async {
        final frames = [
          for (final e in from.sent)
            if (e.$2 == WireKind.deviceGone) e.$3,
        ];
        from.sent.clear();
        for (final body in frames) {
          await to.deliverInbound(
            InboundMessage(
              src: identity,
              srcDevice: dev,
              payload: WireEnvelope.deviceGone(body).encode(),
              provenance: SenderProvenance.signed,
            ),
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }

      // The sibling says it is online; this device answers and compares.
      await mine.deliverInbound(
        InboundMessage(
          src: identity,
          srcDevice: sibling,
          payload: WireEnvelope.presence(sibling.hex).encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(myT.sent.where((e) => e.$2 == WireKind.deviceGone), isNotEmpty,
          reason: 'premise: the comparison was asked for');
      await carry(myT, sib, me);
      await carry(sibT, mine, sibling);

      expect(await myStore.loadMessageById(peer.hex, 'gone'), isNull,
          reason: 'erased on the sibling, still shown here');
      expect(await myStore.loadMessageById(peer.hex, 'kept'), isNotNull,
          reason: 'what the sibling kept must stay');
    });

    for (final offset in clockStandOffsets) {
      test(
        'erasure comparison lifetime follows elapsed time at ${offset}s',
        () async {
          final myStore = await _storage();
          final sibStore = await _storage();
          final myT = _Capture(me);
          final sibT = _Capture(sibling);
          final base = DateTime.now();
          var wall = base;
          var elapsed = base;
          final mine = MessagingService(
            myT,
            myStore,
            now: () => wall,
            retryNow: () => elapsed,
          )..start();
          final sib = MessagingService(sibT, sibStore)..start();
          addTearDown(myStore.close);
          addTearDown(sibStore.close);
          addTearDown(myT.dispose);
          addTearDown(sibT.dispose);
          addTearDown(mine.dispose);
          addTearDown(sib.dispose);
          mine.selfIdentityHex = sib.selfIdentityHex = () async => identity.hex;
          mine.isOwnDevice = (p) async => p == identity || p == sibling;
          sib.isOwnDevice = (p) async => p == identity || p == me;
          mine.myOtherDevices = () async => [sibling];
          sib.myOtherDevices = () async => [me];

          Future<String> requestDeleted(String id) async {
            await _hold(myStore, peer, id);
            await _hold(sibStore, peer, id);
            await sibStore.deleteMessage(peer.hex, id);
            myT.sent.clear();
            sibT.sent.clear();
            await mine.deliverInbound(
              InboundMessage(
                src: identity,
                srcDevice: sibling,
                payload: WireEnvelope.presence(
                  sibling.hex,
                  reply: true,
                ).encode(),
                provenance: SenderProvenance.signed,
              ),
            );
            for (
              var i = 0;
              i < 100 &&
                  !myT.sent.any((frame) => frame.$2 == WireKind.deviceGone);
              i++
            ) {
              await Future<void>.delayed(const Duration(milliseconds: 5));
            }
            final request = myT.sent
                .singleWhere((frame) => frame.$2 == WireKind.deviceGone)
                .$3;
            await sib.deliverInbound(
              InboundMessage(
                src: identity,
                srcDevice: me,
                payload: WireEnvelope.deviceGone(request).encode(),
                provenance: SenderProvenance.signed,
              ),
            );
            return sibT.sent
                .singleWhere((frame) => frame.$2 == WireKind.deviceGone)
                .$3;
          }

          Future<void> receive(String reply) => mine.deliverInbound(
            InboundMessage(
              src: identity,
              srcDevice: sibling,
              payload: WireEnvelope.deviceGone(reply).encode(),
              provenance: SenderProvenance.signed,
            ),
          );

          final active = await requestDeleted('active');
          elapsed = base.add(const Duration(minutes: 14, seconds: 59));
          wall = elapsed.add(Duration(seconds: offset));
          await receive(active);
          expect(await myStore.loadMessageById(peer.hex, 'active'), isNull);

          elapsed = base.add(const Duration(minutes: 16));
          wall = elapsed.add(Duration(seconds: offset));
          final delayed = await requestDeleted('delayed');
          elapsed = base.add(const Duration(minutes: 32));
          wall = elapsed.subtract(Duration(seconds: offset));
          await receive(delayed);
          expect(await myStore.loadMessageById(peer.hex, 'delayed'), isNotNull);
        },
      );
    }

    test('an erase older than the newest page is caught up too', () async {
      // The measured cases on the stand sat deep enough that a new session's
      // first comparison could not reach them.
      var clock = DateTime.now();
      final base = clock.subtract(const Duration(days: 1));
      final sibStore = await _storage();
      await _hold(sibStore, peer, 'm0', at: base);
      await sibStore.deleteMessage(peer.hex, 'm0');
      final sibT = _Capture(sibling);
      final sib = await _service(sibT, sibStore);
      addTearDown(sib.dispose);
      sib.selfIdentityHex = () async => identity.hex;
      sib.isOwnDevice = (p) async => p == identity || p == me;
      sib.myOtherDevices = () async => [me];

      final myStore = await _storage();
      for (var i = 0; i < 401; i++) {
        await _hold(myStore, peer, 'm$i', at: base.add(Duration(seconds: i)));
      }
      final myT = _Capture(me);
      var mine = await _service(myT, myStore, () => clock);
      addTearDown(() => mine.dispose());
      mine.selfIdentityHex = () async => identity.hex;
      mine.isOwnDevice = (p) async => p == identity || p == sibling;
      mine.myOtherDevices = () async => [sibling];

      Future<void> carry(_Capture from, MessagingService to, NodeId dev) async {
        final frames = [
          for (final e in from.sent)
            if (e.$2 == WireKind.deviceGone) e.$3,
        ];
        from.sent.clear();
        for (final body in frames) {
          await to.deliverInbound(
            InboundMessage(
              src: identity,
              srcDevice: dev,
              payload: WireEnvelope.deviceGone(body).encode(),
              provenance: SenderProvenance.signed,
            ),
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }

      for (var round = 1; round <= 2; round++) {
        if (round == 2) {
          await mine.dispose();
          mine = await _service(myT, myStore, () => clock);
          mine.selfIdentityHex = () async => identity.hex;
          mine.isOwnDevice = (p) async => p == identity || p == sibling;
          mine.myOtherDevices = () async => [sibling];
        }
        clock = clock.add(const Duration(minutes: 11));
        await mine.deliverInbound(
          InboundMessage(
            src: identity,
            srcDevice: sibling,
            payload: WireEnvelope.presence(sibling.hex, reply: true).encode(),
            provenance: SenderProvenance.signed,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await carry(myT, sib, me);
        await carry(sibT, mine, sibling);
        if (round == 1) {
          expect(
            await myStore.loadMessageById(peer.hex, 'm0'),
            isNotNull,
            reason: 'the first older page does not reach this message',
          );
        }
      }
      expect(
        await myStore.loadMessageById(peer.hex, 'm0'),
        isNull,
        reason: 'an erase below the newest page was never compared',
      );
    });

    test('an answer nobody asked for erases nothing', () async {
      final myStore = await _storage();
      await _hold(myStore, peer, 'mine');
      final myT = _Capture(me);
      final mine = await _service(myT, myStore);
      addTearDown(mine.dispose);
      mine.selfIdentityHex = () async => identity.hex;
      mine.isOwnDevice = (p) async => p == identity || p == sibling;
      mine.myOtherDevices = () async => [sibling];
      await mine.deliverInbound(
        InboundMessage(
          src: identity,
          srcDevice: sibling,
          payload: WireEnvelope.deviceGone(
            jsonEncode({'d': sibling.hex, 'a': peer.hex, 'ids': ['mine']}),
          ).encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(await myStore.loadMessageById(peer.hex, 'mine'), isNotNull);
    });

    test('an answer can erase only authenticated, requested message IDs',
        () async {
      final myStore = await _storage();
      await _hold(myStore, peer, 'asked');
      final myT = _Capture(me);
      final mine = await _service(myT, myStore);
      addTearDown(mine.dispose);
      mine.selfIdentityHex = () async => identity.hex;
      mine.isOwnDevice = (p) async => p == identity || p == sibling;
      mine.myOtherDevices = () async => [sibling];

      await mine.deliverInbound(
        InboundMessage(
          src: identity,
          srcDevice: sibling,
          payload: WireEnvelope.presence(sibling.hex, reply: true).encode(),
          provenance: SenderProvenance.signed,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(myT.sent.where((e) => e.$2 == WireKind.deviceGone), isNotEmpty);

      // This row arrived after the ask and was never named in it.
      await _hold(myStore, peer, 'late');
      Future<void> answer(List<String> ids, SenderProvenance provenance) =>
          mine.deliverInbound(
            InboundMessage(
              src: identity,
              srcDevice: sibling,
              payload: WireEnvelope.deviceGone(
                jsonEncode({'d': sibling.hex, 'a': peer.hex, 'ids': ids}),
              ).encode(),
              provenance: provenance,
            ),
          );

      await answer(['asked'], SenderProvenance.claimed);
      expect(await myStore.loadMessageById(peer.hex, 'asked'), isNotNull);
      await answer(['late'], SenderProvenance.signed);
      expect(await myStore.loadMessageById(peer.hex, 'late'), isNotNull);
      await answer(['asked'], SenderProvenance.signed);
      expect(await myStore.loadMessageById(peer.hex, 'asked'), isNull);
    });
  });
}
