import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/group_content.dart';
import 'package:xveil/state/messaging.dart';

NodeId _id(int seed) => NodeId(Uint8List.fromList(List.filled(32, seed)));

class _Storage extends HiddenVolumeStorage {
  _Storage()
    : super(({required password, required create}) => FakeKvLogStore());

  Future<void> Function()? afterOutboxRead;

  String? stallKey;
  final readEntered = Completer<void>();
  final releaseRead = Completer<void>();

  @override
  Future<String?> getSetting(String key) async {
    if (key == stallKey) {
      if (!readEntered.isCompleted) readEntered.complete();
      await releaseRead.future;
    }
    return super.getSetting(key);
  }

  @override
  Future<List<OutboxFrame>> pendingOutboxFrames() async {
    final rows = await super.pendingOutboxFrames();
    final afterRead = afterOutboxRead;
    afterOutboxRead = null;
    await afterRead?.call();
    return rows;
  }
}

class _Transport implements VeilTransport, OverlaySessionAdmissionTransport {
  final inbound = StreamController<InboundMessage>.broadcast();
  final peerCounts = StreamController<int>.broadcast();
  final admissions = StreamController<void>.broadcast();
  final blocked = <String, Completer<void>>{};
  final blockedPeers = <NodeId, Completer<void>>{};
  final sent = <({NodeId peer, String id})>[];
  final activeByPeer = <String, int>{};
  final peakByPeer = <String, int>{};
  int active = 0, peak = 0;

  @override
  Future<NodeId> nodeId() async => _id(1);
  @override
  Future<void> send(
    NodeId dst,
    Uint8List payload, {
    bool anonymous = false,
  }) async {
    final id = WireEnvelope.decode(payload).frameId!;
    sent.add((peer: dst, id: id));
    active++;
    if (active > peak) peak = active;
    final count = (activeByPeer[dst.hex] ?? 0) + 1;
    activeByPeer[dst.hex] = count;
    if (count > (peakByPeer[dst.hex] ?? 0)) peakByPeer[dst.hex] = count;
    try {
      await (blocked[id] ?? blockedPeers[dst])?.future;
    } finally {
      active--;
      activeByPeer[dst.hex] = activeByPeer[dst.hex]! - 1;
    }
  }

  @override
  Future<void> sendWithReply(NodeId dst, Uint8List payload) =>
      send(dst, payload, anonymous: true);
  @override
  Future<void> sendReply(int replyId, Uint8List payload) async {}
  @override
  Stream<InboundMessage> messages() => inbound.stream;
  @override
  Stream<int> sessionCount() => peerCounts.stream;
  @override
  Stream<void> get overlaySessionAdmissions => admissions.stream;
  @override
  Future<List<PeerInfo>> peers() async {
    reads++;
    final view = snapshot;
    await readGate?.future;
    return view;
  }

  int reads = 0;
  Completer<void>? readGate;
  List<PeerInfo> snapshot = [];
  @override
  Future<void> dispose() async {
    await inbound.close();
    await peerCounts.close();
    await admissions.close();
  }
}

Future<void> _until(bool Function() check) async {
  for (var i = 0; i < 250; i++) {
    if (check()) return;
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  fail('independent recipient did not progress');
}

void main() {
  late _Storage storage;
  late _Transport transport;
  late MessagingService service;
  late List<Future<void>> runs;
  setUp(() async {
    storage = _Storage();
    await storage.open(password: 'test', createIfMissing: true);
    transport = _Transport();
    service = MessagingService(transport, storage);
    runs = [];
  });
  tearDown(() async {
    for (final gate in [
      ...transport.blocked.values,
      ...transport.blockedPeers.values,
    ]) {
      if (!gate.isCompleted) gate.complete();
    }
    await Future.wait(runs);
    await _until(() => transport.active == 0);
    await service.dispose();
    await transport.dispose();
    await storage.close();
  });
  Future<void> queue(NodeId peer, String id) async {
    await storage.upsertContact(
      Contact(nodeId: peer, status: ContactStatus.accepted),
    );
    await storage.enqueueOutboxFrame(
      id,
      peer.hex,
      WireEnvelope.edit('message', id, seq: 1).withFrameId(id).encode(),
    );
  }

  void flush() => runs.add(service.debugFlushOutboxFrames());

  test('a direct session wakes only its pending group content request', () async {
    var clock = DateTime.now();
    service = MessagingService(transport, storage, now: () => clock);
    final peer = _id(2), other = _id(3);
    service.isOwnDevice = (candidate) async =>
        candidate == peer || candidate == other;
    final request = GroupContentRequest(
      groupId: _id(9),
      contentId: _id(4).hex,
      requester: _id(1),
      nonce: 'one-request',
      tsMs: clock.millisecondsSinceEpoch,
      signature: Uint8List(0),
    );
    for (final destination in [peer, other]) {
      await service.sendGroupContentRequest(
        destination,
        jsonEncode(request.toJson()),
      );
    }
    await _until(() => transport.sent.length == 2);
    final first = transport.sent.singleWhere((f) => f.peer == peer);
    service.onDirectSessionUp(peer);
    await service.debugFlushOutboxFrames();
    expect(transport.sent, hasLength(2));
    clock = clock.add(const Duration(seconds: 2));
    // The first hint arrived during ACK grace. The next periodic pass
    // should already pick up the request even without a further redial.
    await service.debugFlushOutboxFrames();
    for (var i = 0; i < 10; i++) {
      service.onDirectSessionUp(peer);
    }
    await _until(() => transport.sent.length == 3);
    await pumpEventQueue();
    expect(transport.sent, hasLength(3));
    expect(transport.sent.last, first);
    await service.deliverInbound(
      InboundMessage(src: peer, payload: WireEnvelope.ack(first.id).encode()),
    );
    clock = clock.add(const Duration(seconds: 4));
    service.onDirectSessionUp(peer);
    await pumpEventQueue();
    expect(transport.sent, hasLength(3));
  });

  test('silent invitations leave workers for a due recipient', () async {
    var clock = DateTime.now();
    service = MessagingService(transport, storage, now: () => clock);
    final quiet = clock.subtract(const Duration(hours: 5));
    final last = clock.subtract(const Duration(minutes: 1));
    for (var n = 2; n < 7; n++) {
      final peer = _id(n);
      await storage.putSetting(
        'peer_probe:${peer.hex}',
        '${quiet.millisecondsSinceEpoch},${last.millisecondsSinceEpoch}',
      );
      await service.submitContactRequest(peer, 'hello');
    }
    clock = clock.add(const Duration(seconds: 30));
    await queue(_id(7), 'edit:due');
    final pending = Completer<bool>();
    final checked = <NodeId>[];
    service.restorePendingRequest = (peer, _, _) {
      checked.add(peer);
      return pending.future;
    };
    flush();
    try {
      await _until(() => transport.sent.any((f) => f.id == 'edit:due'));
      await pumpEventQueue();
      expect(checked, hasLength(2));
    } finally {
      pending.complete(false);
    }
    await Future.wait(runs);
    await service.debugFlushOutboxFrames();
    await service.debugFlushOutboxFrames();
    expect(checked.toSet(), hasLength(5));
    expect(checked, hasLength(5));
  });

  for (final result in ['admitted', 'failed', 'cancelled', 'replaced']) {
    test('silent request gets one scoped direct check ($result)', () async {
      final peer = _id(2);
      var clock = DateTime.now();
      final quiet = clock.subtract(const Duration(hours: 5));
      final last = clock.subtract(const Duration(minutes: 1));
      await storage.putSetting(
        'peer_probe:${peer.hex}',
        '${quiet.millisecondsSinceEpoch},${last.millisecondsSinceEpoch}',
      );
      service = MessagingService(transport, storage, now: () => clock);
      await service.submitContactRequest(peer, 'hello');
      final id = transport.sent.single.id;
      final request = (await storage.getContact(peer))!.outgoingRequestId;
      final pending = Completer<bool>();
      var checks = 0;
      late bool Function() current;
      service.restorePendingRequest = (target, requestId, valid) {
        expect(target, peer);
        expect(requestId, request);
        current = valid;
        checks++;
        return pending.future;
      };
      clock = clock.add(const Duration(seconds: 30));
      flush();
      await _until(() => checks == 1);
      expect(current(), isTrue);
      if (result == 'cancelled') await service.cancelRequest(peer);
      if (result == 'replaced') service.restorePendingRequest = null;
      if (result == 'cancelled' || result == 'replaced') {
        expect(current(), isFalse);
      }
      pending.complete(result != 'failed');
      await Future.wait(runs);
      clock = clock.add(const Duration(minutes: 1));
      for (var i = 0; i < 3; i++) {
        await service.debugFlushOutboxFrames();
      }
      expect(checks, 1);
      expect(
        transport.sent.where((f) => f.id == id),
        hasLength(result == 'admitted' ? 2 : 1),
      );
      expect((await service.silentFor(peer))!.inHours, 5);
      if (result != 'cancelled') {
        clock = clock.add(const Duration(minutes: 30));
        await service.debugFlushOutboxFrames();
        expect(
          transport.sent.where((f) => f.id == id),
          hasLength(result == 'admitted' ? 3 : 2),
        );
      }
    });
  }

  for (final mapped in [false, true]) {
    test('direct session advances only its pending greeting (mapped=$mapped)', () async {
      final peer = _id(2), other = _id(3);
      final direct = mapped ? _id(8) : peer;
      var clock = DateTime.now();
      service = MessagingService(transport, storage, now: () => clock);
      await service.submitContactRequest(peer, 'hello');
      await service.submitContactRequest(other, 'other');
      final id = transport.sent.first.id;
      final otherId = transport.sent.last.id;
      if (mapped) {
        service.routeFor = (p) => p == peer ? direct : null;
      }
      clock = clock.add(const Duration(seconds: 2));
      for (var i = 0; i < 10; i++) {
        service.onDirectSessionUp(direct);
      }
      await _until(() => transport.sent.length >= 3);
      await pumpEventQueue();
      expect(transport.sent.map((f) => f.id), [id, otherId, id]);
      expect(transport.sent.last.peer, direct);
      clock = clock.add(const Duration(seconds: 1));
      service.onDirectSessionUp(direct);
      await service.debugFlushOutboxFrames();
      expect(transport.sent, hasLength(3));
      await service.cancelRequest(peer);
      clock = clock.add(const Duration(seconds: 3));
      service.onDirectSessionUp(direct);
      await service.debugFlushOutboxFrames();
      expect(transport.sent.where((f) => f.id == id), hasLength(2));
      expect(transport.sent.where((f) => f.id == otherId), hasLength(1));
    });
  }

  for (final stalled in [false, true]) {
    test('early route hint retains grace and the normal deadline (stalled=$stalled)', () async {
      final peer = _id(2);
      var clock = DateTime.now();
      service = MessagingService(transport, storage, now: () => clock)
        ..liveLegDeadline = const Duration(milliseconds: 20);
      if (stalled) transport.blockedPeers[peer] = Completer<void>();
      await service.submitContactRequest(peer, 'hello');
      final id = transport.sent.single.id;
      service.onDirectSessionUp(peer);
      await service.debugFlushOutboxFrames();
      expect(transport.sent, hasLength(1));
      clock = clock.add(const Duration(seconds: 1));
      await service.debugFlushOutboxFrames();
      if (stalled) {
        expect(transport.sent, hasLength(1));
        clock = clock.add(const Duration(seconds: 19));
        await service.debugFlushOutboxFrames();
      }
      expect(transport.sent.map((f) => f.id), [id, id]);
    });
  }

  Future<String> approve(NodeId peer) async {
    await storage.upsertContact(
      Contact(nodeId: peer, status: ContactStatus.pendingIncoming),
    );
    await service.acceptContact(peer);
    return transport.sent.lastWhere((frame) => frame.peer == peer).id;
  }

  test(
    'route recovery keeps a new acceptance outside its first snapshot',
    () async {
      final first = _id(2), second = _id(3);
      var clock = DateTime.now();
      service = MessagingService(transport, storage, now: () => clock);
      final firstId = await approve(first);
      final captured = Completer<void>();
      final resume = Completer<void>();
      storage.afterOutboxRead = () async {
        captured.complete();
        await resume.future;
      };
      clock = clock.add(const Duration(seconds: 8));
      service.onDirectSessionUp(first);
      await captured.future;

      String secondId;
      try {
        secondId = await approve(second);
        clock = clock.add(const Duration(seconds: 8));
        service.onDirectSessionUp(second);
      } finally {
        resume.complete();
      }
      await _until(() => transport.sent.length == 4);
      expect(
        transport.sent.where((frame) => frame.id == firstId),
        hasLength(2),
      );
      expect(
        transport.sent.where((frame) => frame.id == secondId),
        hasLength(2),
      );
    },
  );

  test(
    'one failed recovery read retains the earlier acceptance deadline',
    () async {
      final peer = _id(2);
      var clock = DateTime.now();
      service = MessagingService(transport, storage, now: () => clock);
      final id = await approve(peer);
      final refused = Completer<void>();
      storage.afterOutboxRead = () async {
        refused.complete();
        throw StateError('outbox read refused');
      };
      clock = clock.add(const Duration(seconds: 8));
      service.onDirectSessionUp(peer);
      await refused.future;
      await pumpEventQueue();
      expect(transport.sent.map((frame) => frame.id), [id]);

      await service.debugFlushOutboxFrames();
      expect(transport.sent.map((frame) => frame.id), [id, id]);
    },
  );

  test('an in-progress first acceptance owns its outbox retry', () async {
    final peer = _id(2);
    var clock = DateTime.now();
    service = MessagingService(transport, storage, now: () => clock)
      ..liveLegDeadline = const Duration(milliseconds: 20);
    await storage.upsertContact(
      Contact(nodeId: peer, status: ContactStatus.pendingIncoming),
    );
    final first = transport.blockedPeers[peer] = Completer<void>();
    await service.acceptContact(peer);
    await _until(() => transport.sent.length == 1);
    final id = transport.sent.single.id;

    clock = clock.add(const Duration(seconds: 21));
    await queue(_id(3), 'edit:healthy');
    await service.debugFlushOutboxFrames();
    expect(transport.sent.map((frame) => frame.id), [id, 'edit:healthy']);
    expect(
      transport.active,
      1,
      reason: 'the first transport leg still owns it',
    );

    first.complete();
    await _until(() => transport.active == 0);
    await service.debugFlushOutboxFrames();
    expect(transport.sent.map((frame) => frame.id), [id, 'edit:healthy', id]);
    expect(transport.peakByPeer[peer.hex], 1);
  });

  for (final mappedDevice in [false, true]) {
    test('a recovered direct route wakes its acceptance during an ordinary '
        'send (mappedDevice=$mappedDevice)', () async {
      final peer = _id(2), other = _id(3);
      final directPeer = mappedDevice ? _id(8) : peer;
      var clock = DateTime.now();
      service = MessagingService(transport, storage, now: () => clock);
      for (final contact in [peer, other]) {
        await storage.upsertContact(
          Contact(nodeId: contact, status: ContactStatus.pendingIncoming),
        );
        await service.acceptContact(contact);
      }
      final id = transport.sent.first.id;
      final otherId = transport.sent.last.id;
      await queue(peer, 'edit:held-during-recovery');
      final held = transport.blocked['edit:held-during-recovery'] =
          Completer<void>();
      flush();
      await _until(() => transport.active == 1);

      clock = clock.add(const Duration(seconds: 8));
      if (mappedDevice) {
        service.routeFor = (identity) => identity == peer ? directPeer : null;
      }
      for (var i = 0; i < 10; i++) {
        service.onDirectSessionUp(directPeer);
      }
      Iterable<({NodeId peer, String id})> sends(String frameId) =>
          transport.sent.where((frame) => frame.id == frameId);
      await _until(() => sends(id).length == 2);
      expect(sends(id).last.peer, directPeer);
      expect(held.isCompleted, isFalse);
      expect(sends(otherId), hasLength(1));
      await pumpEventQueue();
      expect(sends(id), hasLength(2));

      await service.deliverInbound(
        InboundMessage(src: peer, payload: WireEnvelope.ack(id).encode()),
      );
      clock = clock.add(const Duration(seconds: 8));
      service.onDirectSessionUp(directPeer);
      await pumpEventQueue();
      expect(sends(id), hasLength(2));
      expect(
        (await storage.pendingOutboxFrames()).map((f) => f.frameId),
        isNot(contains(id)),
      );
    });
  }

  for (final heldFirstAttempt in [false, true]) {
    test('a direct route hint survives the ACK grace '
        '(heldFirstAttempt=$heldFirstAttempt)', () async {
      final peer = _id(2);
      var clock = DateTime.now();
      service = MessagingService(transport, storage, now: () => clock)
        ..liveLegDeadline = const Duration(milliseconds: 20);
      await storage.upsertContact(
        Contact(nodeId: peer, status: ContactStatus.pendingIncoming),
      );
      final first = heldFirstAttempt
          ? (transport.blockedPeers[peer] = Completer<void>())
          : null;
      await service.acceptContact(peer);
      final id = transport.sent.single.id;

      clock = clock.add(const Duration(seconds: 1));
      service.onDirectSessionUp(peer);
      await service.debugFlushOutboxFrames();
      expect(transport.sent.map((frame) => frame.id), [id]);

      clock = clock.add(const Duration(seconds: 2));
      if (first != null) {
        await service.debugFlushOutboxFrames();
        expect(transport.sent.map((frame) => frame.id), [id]);
        first.complete();
        await _until(() => transport.active == 0);
      }
      await service.debugFlushOutboxFrames();
      expect(transport.sent.map((frame) => frame.id), [id, id]);
      expect(transport.peakByPeer[peer.hex], 1);
    });
  }

  test('late mesh admission wakes only the returning group member', () async {
    final peer = _id(2), offline = _id(3);
    var clock = DateTime.now();
    service = MessagingService(transport, storage, now: () => clock)..start();
    transport.peerCounts.add(1);
    for (final who in [peer, offline]) {
      await storage.upsertContact(
        Contact(nodeId: who, status: ContactStatus.accepted),
      );
      await service.sendGroupSnapshot(who, _id(7).hex, '{}');
    }
    await _until(() => transport.sent.length == 2);
    final first = transport.sent.singleWhere((f) => f.peer == peer);
    for (var attempt = 1; attempt < 4; attempt++) {
      clock = clock.add(const Duration(seconds: 100));
      await service.debugFlushOutboxFrames();
    }
    expect(transport.sent, hasLength(8));
    clock = clock.add(const Duration(seconds: 11));
    transport.snapshot = [
      PeerInfo(
        nodeId: peer,
        state: PeerState.active,
        direction: PeerDirection.inbound,
        transport: 'tcp://[201::2]:9000',
      ),
      PeerInfo(
        nodeId: offline,
        state: PeerState.closed,
        direction: PeerDirection.outbound,
        transport: 'tcp://[201::3]:9000',
      ),
    ];
    transport.admissions.add(null);
    await pumpEventQueue(times: 100);
    expect(transport.sent, hasLength(9));
    expect(transport.sent.last, first);
    transport.admissions.add(null);
    await pumpEventQueue();
    expect(transport.sent, hasLength(9));
    expect(await storage.pendingOutboxFrames(), hasLength(2));
  });

  test(
    'an admission burst rechecks the routed device after a slow read',
    () async {
      final peer = _id(2), device = _id(4);
      var clock = DateTime.now();
      service = MessagingService(transport, storage, now: () => clock)..start();
      await storage.upsertContact(
        Contact(nodeId: peer, status: ContactStatus.accepted),
      );
      await service.sendGroupSnapshot(peer, _id(7).hex, '{}');
      await _until(() => transport.sent.length == 1);
      service.routeFor = (id) => id == peer ? device : null;
      clock = clock.add(const Duration(seconds: 11));
      final gate = transport.readGate = Completer<void>();
      final reads = transport.reads;
      transport.admissions.add(null);
      await _until(() => transport.reads > reads);
      transport.snapshot = [
        PeerInfo(
          nodeId: device,
          state: PeerState.active,
          direction: PeerDirection.inbound,
          transport: 'tcp://[201::4]:9000',
        ),
      ];
      for (var i = 0; i < 10; i++) {
        transport.admissions.add(null);
      }
      await pumpEventQueue();
      expect(transport.reads, reads + 1);
      gate.complete();
      await _until(() => transport.sent.length == 2);
      expect(transport.reads, reads + 2);
      expect(transport.sent.last.id, transport.sent.first.id);
      expect(transport.sent.last.peer, device);
    },
  );

  test(
    'mesh recovery respects the receipt grace for chunked snapshots',
    () async {
      final peer = _id(2);
      var clock = DateTime.now();
      service = MessagingService(transport, storage, now: () => clock)..start();
      await storage.upsertContact(
        Contact(nodeId: peer, status: ContactStatus.accepted),
      );
      await service.sendGroupSnapshot(peer, _id(7).hex, jsonEncode('x' * 2000));
      await _until(() => transport.sent.length == 2);
      final first = transport.sent.map((f) => f.id).toSet();
      expect(first, hasLength(2));
      expect(first, everyElement(startsWith('grpc:')));
      transport.snapshot = [
        PeerInfo(
          nodeId: peer,
          state: PeerState.active,
          direction: PeerDirection.inbound,
          transport: 'tcp://[201::2]:9000',
        ),
      ];
      clock = clock.add(const Duration(seconds: 9));
      transport.admissions.add(null);
      await pumpEventQueue();
      await service.debugFlushOutboxFrames();
      expect(transport.sent, hasLength(2));
      clock = clock.add(const Duration(seconds: 1));
      await service.debugFlushOutboxFrames();
      expect(transport.sent.skip(2).map((f) => f.id), unorderedEquals(first));
    },
  );

  for (final nativeAdmission in [false, true]) {
    test('overlay recovery retries a contact acceptance without a direct '
        'session (native admission: $nativeAdmission)', () async {
      final peer = _id(2);
      var clock = DateTime.now();
      service = MessagingService(
        transport,
        storage,
        anonymous: true,
        now: () => clock,
      )..start();
      transport.peerCounts.add(nativeAdmission ? 2 : 0);
      await storage.upsertContact(
        Contact(nodeId: peer, status: ContactStatus.pendingIncoming),
      );
      await service.acceptContact(peer);
      final id = transport.sent.single.id;

      clock = clock.add(const Duration(seconds: 11));
      await service.debugFlushOutboxFrames();
      expect(transport.sent.map((frame) => frame.id), [id]);
      if (nativeAdmission) {
        transport.admissions.add(null);
      } else {
        transport.peerCounts.add(1);
      }
      await _until(() => transport.sent.length == 2);
      expect(transport.sent.map((frame) => frame.id), [id, id]);

      transport.admissions.add(null);
      await pumpEventQueue();
      expect(transport.sent.map((frame) => frame.id), [id, id]);
      expect((await storage.pendingOutboxFrames()).single.frameId, id);
    });
  }

  test('a late relay recipient gets one more small group retry', () async {
    final peer = _id(2);
    var clock = DateTime.now();
    service = MessagingService(transport, storage, now: () => clock);
    await storage.upsertContact(
      Contact(nodeId: peer, status: ContactStatus.accepted),
    );
    final id = 'grp:${_id(3).hex}:${_id(4).hex}:${peer.hex}';
    final chunk = 'grpc:$id:0';
    final confirmed = 'grp:${_id(3).hex}:${_id(5).hex}:${peer.hex}';
    final frames = {
      id: const WireEnvelope.groupEntry('{}'),
      confirmed: const WireEnvelope.groupEntry('{"confirmed":true}'),
      'grp:wrong-type': WireEnvelope.edit('message', 'text', seq: 1),
      chunk: const WireEnvelope.groupEntryChunk('{}'),
      'edit:ordinary': WireEnvelope.edit('message', 'text', seq: 1),
    };
    for (final entry in frames.entries) {
      await storage.enqueueOutboxFrame(
        entry.key,
        peer.hex,
        entry.value.withFrameId(entry.key).encode(),
      );
    }
    expect(await storage.pendingOutboxFrames(), hasLength(frames.length));
    service.start();
    await pumpEventQueue();
    for (var attempt = 0; attempt < 4; attempt++) {
      if (attempt > 0) clock = clock.add(const Duration(seconds: 90));
      await service.debugFlushOutboxFrames();
    }
    expect(transport.sent, hasLength(4 * frames.length));

    // The local session recovers first. The peer misses that flush and
    // connects 27 seconds later without any further local session event.
    transport.peerCounts.add(0);
    clock = clock.add(const Duration(seconds: 12));
    transport.peerCounts.add(1);
    final recovered = 5 * frames.length;
    await _until(() => transport.sent.length == recovered);
    await pumpEventQueue();
    await service.deliverInbound(
      InboundMessage(src: peer, payload: WireEnvelope.ack(confirmed).encode()),
    );
    clock = clock.add(const Duration(seconds: 27));
    await service.debugFlushOutboxFrames();
    expect(transport.sent, hasLength(recovered));
    clock = clock.add(const Duration(seconds: 13));
    await service.debugFlushOutboxFrames();
    expect(transport.sent.skip(recovered).map((frame) => frame.id), [id]);

    // Additional admissions must not reset the exponent or rearm the retry.
    transport.admissions.add(null);
    await pumpEventQueue();
    clock = clock.add(const Duration(seconds: 90));
    await service.debugFlushOutboxFrames();
    expect(transport.sent, hasLength(recovered + 1));
    expect(
      (await storage.pendingOutboxFrames()).map((f) => f.frameId),
      unorderedEquals(frames.keys.where((key) => key != confirmed)),
    );
  });

  for (final graceExpired in [false, true]) {
    test(
      'overlay recovery advances ordinary durable retries (grace=$graceExpired)',
      () async {
        final peer = _id(2);
        var clock = DateTime.now();
        service = MessagingService(transport, storage, now: () => clock)
          ..start();
        const id = 'edit:after-outage';
        await queue(peer, id);
        for (var attempt = 0; attempt < 4; attempt++) {
          if (attempt > 0) clock = clock.add(const Duration(seconds: 90));
          await service.debugFlushOutboxFrames();
        }
        expect(transport.sent.map((frame) => frame.id), List.filled(4, id));

        transport.peerCounts.add(0);
        clock = clock.add(Duration(seconds: graceExpired ? 11 : 9));
        transport.admissions.add(null);
        await pumpEventQueue();
        expect(transport.sent, hasLength(4));

        transport.peerCounts.add(1);
        if (!graceExpired) {
          await pumpEventQueue();
          await service.debugFlushOutboxFrames();
          expect(transport.sent, hasLength(4));
          clock = clock.add(const Duration(seconds: 1));
          await service.debugFlushOutboxFrames();
        }
        await _until(() => transport.sent.length == 5);
        expect(transport.sent.last.id, id);
        expect((await storage.pendingOutboxFrames()).single.frameId, id);
      },
    );
  }

  test('a repeated approval coalesces with an active outbox retry', () async {
    final peer = _id(2);
    service.liveLegDeadline = const Duration(milliseconds: 20);
    await storage.upsertContact(
      Contact(nodeId: peer, status: ContactStatus.accepted),
    );
    final id = 'accept:${peer.hex}:stored';
    await storage.enqueueOutboxFrame(
      id,
      peer.hex,
      const WireEnvelope.accept().withFrameId(id).encode(),
    );
    transport.blocked[id] = Completer<void>();
    await service.debugFlushOutboxFrames();
    expect(transport.sent.map((frame) => frame.id), [id]);
    expect(transport.active, 1);

    await service.acceptContact(peer);
    expect(transport.sent.map((frame) => frame.id), [id]);
    expect((await storage.pendingOutboxFrames()).single.frameId, id);
    expect(transport.peakByPeer[peer.hex], 1);
  });

  test(
    'a stalled recipient cannot hold a healthy recipient behind it',
    () async {
      await queue(_id(2), 'edit:slow');
      await queue(_id(3), 'edit:healthy');
      transport.blocked['edit:slow'] = Completer<void>();
      flush();
      await _until(() => transport.sent.any((f) => f.id == 'edit:slow'));
      await _until(() => transport.sent.any((f) => f.id == 'edit:healthy'));
      expect(transport.blocked['edit:slow']!.isCompleted, isFalse);
      expect(transport.peak, 2);
    },
  );

  test(
    'a long first-peer backlog cannot consume every slot in a pass',
    () async {
      for (var i = 0; i < 24; i++) {
        await queue(_id(2), 'edit:slow-$i');
      }
      await queue(_id(3), 'edit:healthy');
      transport.blocked['edit:slow-0'] = Completer<void>();
      flush();
      await _until(() => transport.sent.any((f) => f.id == 'edit:healthy'));
      expect(transport.blocked['edit:slow-0']!.isCompleted, isFalse);
      transport.blocked['edit:slow-0']!.complete();
      await Future.wait(runs);
      expect(transport.sent, hasLength(16));
      expect(transport.sent.where((f) => f.peer == _id(2)), hasLength(15));
      expect(await storage.pendingOutboxFrames(), hasLength(25));
    },
  );

  test(
    'one stalled presence read does not hold a healthy outbox recipient',
    () async {
      final slow = _id(2), healthy = _id(3);
      await queue(slow, 'edit:slow');
      await queue(healthy, 'edit:healthy');
      storage.stallKey = 'peer_seen:${slow.hex}';
      flush();
      try {
        await storage.readEntered.future.timeout(const Duration(seconds: 2));
        await _until(
          () => transport.sent.any((frame) => frame.id == 'edit:healthy'),
        );
        expect(storage.releaseRead.isCompleted, isFalse);
      } finally {
        storage.releaseRead.complete();
        await Future.wait(runs);
      }
      expect(
        transport.sent.map((frame) => frame.id),
        unorderedEquals(['edit:slow', 'edit:healthy']),
      );
    },
  );

  test('only four recipient lanes may be active at once', () async {
    for (var i = 0; i < 6; i++) {
      final id = 'edit:peer-$i';
      await queue(_id(i + 2), id);
      transport.blocked[id] = Completer<void>();
    }
    flush();
    await _until(() => transport.active == 4);
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(transport.sent, hasLength(4));
    transport.blocked[transport.sent.first.id]!.complete();
    await _until(() => transport.sent.length == 5);
    expect(transport.peak, 4);
  });

  test(
    'each recipient keeps serial order while other recipients progress',
    () async {
      for (var i = 0; i < 4; i++) {
        await queue(_id(2), 'edit:A-$i');
      }
      for (var i = 0; i < 4; i++) {
        await queue(_id(3), 'edit:B-$i');
      }
      transport.blocked['edit:A-0'] = Completer<void>();
      transport.blocked['edit:B-0'] = Completer<void>();
      flush();
      await _until(() => transport.sent.length == 2);
      expect(
        transport.sent.map((f) => f.id),
        containsAll(['edit:A-0', 'edit:B-0']),
      );
      transport.blocked['edit:B-0']!.complete();
      await _until(
        () => transport.sent.where((f) => f.peer == _id(3)).length == 4,
      );
      expect(transport.sent.where((f) => f.peer == _id(2)), hasLength(1));
      transport.blocked['edit:A-0']!.complete();
      await Future.wait(runs);
      for (final row in [(_id(2), 'A'), (_id(3), 'B')]) {
        expect(transport.sent.where((f) => f.peer == row.$1).map((f) => f.id), [
          for (var i = 0; i < 4; i++) 'edit:${row.$2}-$i',
        ]);
      }
      expect(transport.peakByPeer.values, everyElement(1));
    },
  );

  test(
    'the existing deadline lets the pass finish without cancelling transport',
    () async {
      await queue(_id(2), 'edit:slow');
      await queue(_id(3), 'edit:healthy');
      transport.blocked['edit:slow'] = Completer<void>();
      service.liveLegDeadline = const Duration(milliseconds: 20);
      flush();
      await Future.wait(runs).timeout(const Duration(seconds: 1));
      expect(transport.blocked['edit:slow']!.isCompleted, isFalse);
      expect(
        transport.sent.map((f) => f.id),
        containsAll(['edit:slow', 'edit:healthy']),
      );
      expect(await storage.pendingOutboxFrames(), hasLength(2));
    },
  );

  test(
    'a timed-out recipient defers its unsent tail in the same pass',
    () async {
      for (var i = 0; i < 4; i++) {
        final id = 'edit:slow-$i';
        await queue(_id(2), id);
        transport.blocked[id] = Completer<void>();
      }
      await queue(_id(3), 'edit:healthy');
      service.liveLegDeadline = const Duration(milliseconds: 20);
      flush();
      await Future.wait(runs).timeout(const Duration(seconds: 1));
      expect(transport.sent.where((f) => f.peer == _id(2)), hasLength(1));
      expect(transport.sent.any((f) => f.id == 'edit:healthy'), isTrue);
      expect(await storage.pendingOutboxFrames(), hasLength(5));
    },
  );

  for (final failsLate in [false, true]) {
    test(
      'a late ${failsLate ? 'failure' : 'completion'} gates retries only for its own recipient',
      () async {
        var clock = DateTime.now();
        service = MessagingService(transport, storage, now: () => clock);
        await queue(_id(2), 'edit:slow');
        await queue(_id(3), 'edit:healthy');
        final gate = Completer<void>();
        transport.blocked['edit:slow'] = gate;
        service.liveLegDeadline = const Duration(milliseconds: 20);
        flush();
        await Future.wait(runs).timeout(const Duration(seconds: 1));
        clock = clock.add(const Duration(seconds: 31));
        flush();
        await Future.wait(runs).timeout(const Duration(seconds: 1));
        expect(transport.sent.where((f) => f.peer == _id(2)), hasLength(1));
        expect(transport.sent.where((f) => f.peer == _id(3)), hasLength(2));
        transport.blocked.remove('edit:slow');
        if (failsLate) {
          gate.completeError(StateError('late source failure'));
        } else {
          gate.complete();
        }
        await _until(() => transport.active == 0);
        await Future<void>.delayed(Duration.zero);
        flush();
        await Future.wait(runs).timeout(const Duration(seconds: 1));
        expect(transport.sent.where((f) => f.peer == _id(2)), hasLength(2));
        expect(await storage.pendingOutboxFrames(), hasLength(2));
      },
    );
  }

  test('an ACK cancels a fifth recipient before its lane starts', () async {
    for (var i = 0; i < 5; i++) {
      final id = 'edit:peer-$i';
      await queue(_id(i + 2), id);
      transport.blocked[id] = Completer<void>();
    }
    flush();
    await _until(() => transport.active == 4);
    service.debugRetireOutboxFrame(_id(6).hex, 'edit:peer-4');
    for (var i = 0; i < 100; i++) {
      if ((await storage.pendingOutboxFrames()).length == 4) break;
      await Future<void>.delayed(Duration.zero);
    }
    expect(await storage.pendingOutboxFrames(), hasLength(4));
    for (final gate in transport.blocked.values) {
      if (!gate.isCompleted) gate.complete();
    }
    await Future.wait(runs);
    expect(transport.sent.any((f) => f.id == 'edit:peer-4'), isFalse);
  });
}
