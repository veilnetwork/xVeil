import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/data/transport/loopback_transport.dart';
import 'package:xveil/data/transport/nostr_mail.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/messaging.dart';

import 'support/fake_hv_container.dart';

NodeId _id(int n) => NodeId(Uint8List(32)..fillRange(0, 32, n));

class _Link extends LoopbackTransport {
  _Link() : super(localNodeId: _id(1));
  final entered = Completer<void>(), release = Completer<void>();
  final input = StreamController<InboundMessage>.broadcast();
  final sent = <WireEnvelope>[];
  final acknowledgements = <String>[];
  int active = 0, maxActive = 0;
  bool hold = true;
  bool failGroups = false;
  Future<void> Function(WireEnvelope)? afterGroupSend;

  @override
  Stream<InboundMessage> messages() => input.stream;

  @override
  Future<void> send(
    NodeId dst,
    Uint8List payload, {
    bool anonymous = false,
  }) async {
    final wire = WireEnvelope.decode(payload);
    if (wire.kind == WireKind.groupEntry ||
        wire.kind == WireKind.groupEntryChunk) {
      active++;
      if (active > maxActive) maxActive = active;
      try {
        if (failGroups) throw StateError('fixture transport refusal');
        if (hold && !entered.isCompleted) {
          entered.complete();
          await release.future;
        }
        sent.add(wire);
        await afterGroupSend?.call(wire);
      } finally {
        active--;
      }
    }
    if (wire.kind == WireKind.ack) acknowledgements.add(wire.id!);
  }

  void inject(WireEnvelope frame) => input.add(
    InboundMessage(
      src: _id(2),
      provenance: SenderProvenance.sessionPeer,
      payload: frame.encode(),
    ),
  );

  @override
  Future<void> dispose() async {
    await input.close();
    await super.dispose();
  }
}

class _RefusingRoute extends Fake implements NostrChatRoute {
  @override
  NodeId get peer => _id(2);

  @override
  bool groups = true;
  @override
  Future<bool> Function() allowed = () async => true;

  final refusals = <void Function()>[];
  bool Function()? stillCurrent;

  @override
  Future<int> deposit(
    Uint8List wire, {
    bool Function(String frameId)? groupCurrent,
    void Function(String frameId)? onGroupRefused,
  }) async {
    final id = WireEnvelope.decode(wire).frameId!;
    if (groupCurrent != null) stillCurrent = () => groupCurrent(id);
    if (groupCurrent?.call(id) == false) return 0;
    refusals.add(() => onGroupRefused!(id));
    return 0;
  }
}

class _ExpiringLink extends _Link implements BoundedReliableTransport {
  final attempts = <WireEnvelope>[];

  @override
  Future<void> sendBoundedReliable(NodeId dst, Uint8List payload) async {
    attempts.add(WireEnvelope.decode(payload));
    throw TimeoutException('expired in local admission');
  }
}

Future<void> _until(Future<bool> Function() check) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (!await check() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class _FailedOutbox extends HiddenVolumeStorage {
  _FailedOutbox(super.opener);
  @override
  Future<void> enqueueOutboxFrame(
    String id,
    String peer,
    Uint8List wire,
  ) async => throw StateError('fixture persistence refusal');

  @override
  Future<void> enqueueOutboxTransfer(List<OutboxFrame> frames) async =>
      throw StateError('fixture transfer persistence refusal');
}

class _DeferredBatchRetirement extends HiddenVolumeStorage {
  _DeferredBatchRetirement(super.opener);
  final entered = Completer<void>(), release = Completer<void>();

  @override
  Future<List<String>> ackOutboxFrames(
    Iterable<String> frameIds, {
    required String fromPeerHex,
  }) async {
    entered.complete();
    await release.future;
    return super.ackOutboxFrames(frameIds, fromPeerHex: fromPeerHex);
  }
}

Future<({HiddenVolumeStorage store, _Link link, MessagingService service})>
_rig({
  HiddenVolumeStorage? supplied,
  DateTime Function()? now,
  _Link? transport,
}) async {
  final store =
      supplied ?? HiddenVolumeStorage(FakeHvContainer().passwordOpener);
  await store.open(password: 'fixture', createIfMissing: true);
  await store.upsertContact(
    Contact(nodeId: _id(2), status: ContactStatus.accepted),
  );
  final link = transport ?? _Link();
  final service = MessagingService(link, store, now: now);
  addTearDown(() async {
    if (!link.release.isCompleted) link.release.complete();
    await service.dispose();
    await link.dispose();
    await store.close();
  });
  return (store: store, link: link, service: service);
}

void main() {
  for (final replaceRoute in [false, true]) {
    test(
      'Nostr starts during a stalled live send and rechecks '
      '${replaceRoute ? "the route" : "the group binding"} before writing',
      () async {
        final r = await _rig();
        final route = _RefusingRoute();
        r.service.nostrRouteFor = (_) => route;
        final send = r.service.sendGroupSnapshot(_id(2), 'ab' * 32, '{}');
        await r.link.entered.future.timeout(const Duration(seconds: 2));
        expect(route.refusals, hasLength(1));
        expect(route.stillCurrent!(), isTrue);
        if (replaceRoute) {
          r.service.nostrRouteFor = null;
        } else {
          r.service.onGroupEntry = (_, _) async => true;
        }
        expect(route.stillCurrent!(), isFalse);
        r.link.release.complete();
        await send;
        expect(await r.store.pendingOutboxFrames(), hasLength(1));
      },
    );
  }

  test(
    'silent group retry rechecks its binding after mailbox consent',
    () async {
      final now = DateTime.now();
      final r = await _rig(now: () => now);
      final peer = _id(2);
      await r.store.putSetting(
        'peer_probe:${peer.hex}',
        '${now.subtract(const Duration(hours: 5)).millisecondsSinceEpoch},'
            '${now.millisecondsSinceEpoch}',
      );
      final id = 'grp:${'ab' * 32}:${'cd' * 32}:${peer.hex}';
      await r.store.enqueueOutboxFrame(
        id,
        peer.hex,
        const WireEnvelope.groupEntry('{}').withFrameId(id).encode(),
      );
      final route = _RefusingRoute();
      r.service.nostrRouteFor = (_) => route;
      var checked = false;
      route.allowed = () async {
        checked = true;
        r.service.onGroupEntry = (_, _) async => true;
        return true;
      };
      await r.service.debugFlushOutboxFrames();
      expect(checked, isTrue);
      expect(route.refusals, isEmpty);
      expect(await r.store.pendingOutboxFrames(), hasLength(1));
      route.allowed = () async => true;
      await r.service.debugFlushOutboxFrames();
      expect(route.refusals, hasLength(1));
      expect(r.link.sent, isEmpty);
    },
  );

  test(
    'silent group mail respects consent, pacing and the live probe',
    () async {
      var now = DateTime.now();
      final r = await _rig(transport: _Link()..hold = false, now: () => now);
      final peer = _id(2);
      final quiet = now.subtract(const Duration(hours: 5));
      final last = now.subtract(const Duration(minutes: 1));
      final probe =
          '${quiet.millisecondsSinceEpoch},${last.millisecondsSinceEpoch}';
      await r.store.putSetting('peer_probe:${peer.hex}', probe);
      const id = 'grp:pending';
      await r.store.enqueueOutboxFrame(
        id,
        peer.hex,
        const WireEnvelope.groupEntry('{}').withFrameId(id).encode(),
      );
      final route = _RefusingRoute()..groups = false;
      r.service.nostrRouteFor = (_) => route;
      final flush = r.service.debugFlushOutboxFrames;
      await flush();
      route.groups = true;
      route.allowed = () async => false;
      await flush();
      route.allowed = () async {
        r.service.nostrRouteFor = null;
        return true;
      };
      await flush();
      expect(route.refusals, isEmpty);
      route.allowed = () async => true;
      r.service.nostrRouteFor = (_) => route;
      await flush();
      await flush();
      expect(route.refusals, hasLength(1));
      expect(r.link.sent, isEmpty);
      expect(await r.store.getSetting('peer_probe:${peer.hex}'), probe);
      expect(await r.store.pendingOutboxFrames(), hasLength(1));
      now = now.add(const Duration(seconds: 30));
      await flush();
      expect(route.refusals, hasLength(2));
      expect(r.link.sent, isEmpty);
      r.service.nostrRouteFor = null;
      r.service.onDirectSessionUp(peer);
      await _until(() async => r.link.sent.isNotEmpty);
      expect(r.link.sent.single.frameId, id);
      r.service.onDirectSessionUp(peer);
      now = now.add(const Duration(seconds: 30));
      await flush();
      expect(r.link.sent, hasLength(1));
      expect(await r.store.getSetting('peer_probe:${peer.hex}'), probe);
    },
  );

  test(
    'only the first refused snapshot retries after its receipt grace',
    () async {
      var now = DateTime.now();
      final link = _Link()..hold = false;
      final r = await _rig(transport: link, now: () => now);
      final route = _RefusingRoute();
      r.service.nostrRouteFor = (_) => route;
      for (final gid in ['ab', 'cd']) {
        await r.service.sendGroupSnapshot(_id(2), gid * 32, '{}');
      }
      expect(route.refusals, hasLength(2));
      route.refusals.first();
      r.service.nostrRouteFor = (_) => _RefusingRoute();
      route.refusals.last();
      r.service.nostrRouteFor = (_) => route;
      now = now.add(const Duration(milliseconds: 2999));
      await r.service.debugFlushOutboxFrames();
      expect(link.sent, hasLength(2));
      now = now.add(const Duration(milliseconds: 1));
      await r.service.debugFlushOutboxFrames();
      expect(link.sent, hasLength(3));
      expect(link.sent.last.encode(), link.sent.first.encode());
      expect(route.refusals, hasLength(3));
      route.refusals.last();
      now = now.add(const Duration(seconds: 4));
      await r.service.debugFlushOutboxFrames();
      expect(link.sent, hasLength(3));
      expect(await r.store.pendingOutboxFrames(), hasLength(2));
    },
  );

  for (final wait in [true, false]) {
    test(
      'expired initial group send retains ordinary retry (wait=$wait)',
      () async {
        var now = DateTime.now();
        final link = _ExpiringLink()..hold = false;
        final r = await _rig(transport: link, now: () => now);
        await r.service.sendGroupSnapshot(
          _id(2),
          'ab' * 32,
          '{"initial":true}',
          awaitInitialSend: wait,
        );
        await _until(() async => link.attempts.isNotEmpty);
        final saved = (await r.store.pendingOutboxFrames()).single;
        expect(link.attempts.single.encode(), saved.wire);
        expect(link.sent, isEmpty);
        now = now.add(const Duration(seconds: 21));
        await r.service.debugFlushOutboxFrames();
        expect(link.attempts, hasLength(1));
        expect(link.sent.single.encode(), saved.wire);
        expect(await r.store.pendingOutboxFrames(), hasLength(1));
        await r.service.deliverInbound(
          InboundMessage(
            src: _id(2),
            provenance: SenderProvenance.sessionPeer,
            payload: WireEnvelope.ack(saved.frameId).encode(),
          ),
        );
        expect(await r.store.pendingOutboxFrames(), isEmpty);
      },
    );
  }

  test('chunked snapshots bypass bounded foreground admission', () async {
    final link = _ExpiringLink()..hold = false;
    final r = await _rig(transport: link);
    await r.service.sendGroupSnapshot(
      _id(2),
      'ab' * 32,
      jsonEncode({'text': 'a' * 4500}),
    );
    expect(link.attempts, isEmpty);
    expect(link.sent.length, greaterThan(1));
    expect(link.sent.every((e) => e.kind == WireKind.groupEntryChunk), isTrue);
  });

  test('ordinary snapshots retain their initial transport wait', () async {
    final r = await _rig();
    var completed = false;
    final send = r.service
        .sendGroupSnapshot(_id(2), 'ab' * 32, '{}')
        .then((_) => completed = true);
    await r.link.entered.future;
    await Future<void>.delayed(Duration.zero);
    expect(completed, isFalse);
    r.link.release.complete();
    await send;
    expect(completed, isTrue);
    expect(await r.store.pendingOutboxFrames(), hasLength(1));
  });

  for (final chunked in [false, true]) {
    test(
      'a held group sync response does not hold later chat (chunked=$chunked)',
      () async {
        final store = HiddenVolumeStorage(FakeHvContainer().passwordOpener);
        await store.open(password: 'fixture', createIfMissing: true);
        final peer = _id(2);
        await store.upsertContact(
          Contact(nodeId: peer, status: ContactStatus.accepted),
        );
        final link = _Link();
        final service = MessagingService(link, store)..start();
        service.onGroupEntry = (_, _) async {
          await service.sendGroupSnapshot(
            peer,
            'ab' * 32,
            jsonEncode({'fixture': 'x' * (chunked ? 7000 : 10)}),
            awaitInitialSend: false,
          );
          return true;
        };
        try {
          link.inject(
            WireEnvelope.groupEntry('{"sreq":1}').withFrameId('sync-ask'),
          );
          await link.entered.future.timeout(const Duration(seconds: 2));
          link.inject(WireEnvelope.message('independent chat', id: 'post'));
          await _until(
            () async => (await store.loadMessages(peer.hex)).isNotEmpty,
          );
          expect((await store.loadMessages(peer.hex)).map((m) => m.body), [
            'independent chat',
          ]);
          final pending = await store.pendingOutboxFrames();
          expect(
            pending.length,
            chunked ? greaterThan(1) : 1,
            reason:
                'the entire response must be durable before ingress proceeds',
          );
        } finally {
          link.release.complete();
          await service.dispose();
          await link.dispose();
          await store.close();
        }
      },
    );
  }

  for (final chunked in [false, true]) {
    test(
      'confirmed queued sync work is not sent after lane release (chunked=$chunked)',
      () async {
        final r = await _rig();
        await r.service.sendGroupSnapshot(
          _id(2),
          'ab' * 32,
          '{"held":true}',
          awaitInitialSend: false,
        );
        await r.link.entered.future;
        await r.service.sendGroupSnapshot(
          _id(2),
          'ab' * 32,
          jsonEncode({'queued': 'x' * (chunked ? 7000 : 10)}),
          awaitInitialSend: false,
        );
        final rows = await r.store.pendingOutboxFrames();
        final queued = rows.where((row) {
          final env = WireEnvelope.decode(row.wire);
          return chunked
              ? env.kind == WireKind.groupEntryChunk
              : env.body.contains('queued');
        }).toList();
        expect(queued.length, chunked ? greaterThan(1) : 1);
        final ackId = chunked
            ? 'grpa:${parseGroupEntryChunk(WireEnvelope.decode(queued.first.wire).body).transferId}'
            : queued.single.frameId;
        await r.service.deliverInbound(
          InboundMessage(
            src: _id(2),
            provenance: SenderProvenance.sessionPeer,
            payload: WireEnvelope.ack(ackId).encode(),
          ),
        );
        await _until(
          () async => (await r.store.pendingOutboxFrames()).length == 1,
        );
        expect(await r.store.pendingOutboxFrames(), hasLength(1));
        final drained = Completer<void>();
        r.link.afterGroupSend = (env) async {
          if (env.body == '{"barrier":true}') drained.complete();
        };
        await r.service.sendGroupSnapshot(
          _id(2),
          'ab' * 32,
          '{"barrier":true}',
          awaitInitialSend: false,
        );
        r.link.release.complete();
        await drained.future.timeout(const Duration(seconds: 2));
        expect(r.link.sent.map((env) => env.body), [
          '{"held":true}',
          '{"barrier":true}',
        ]);
      },
    );
  }

  test('an Outbox retry ACK cancels its waiting first sync attempt', () async {
    var now = DateTime.now();
    final r = await _rig(now: () => now);
    await r.service.sendGroupSnapshot(
      _id(2),
      'ab' * 32,
      '{"held":true}',
      awaitInitialSend: false,
    );
    await r.link.entered.future;
    await r.service.sendGroupSnapshot(
      _id(2),
      'ab' * 32,
      '{"retry":true}',
      awaitInitialSend: false,
    );
    r.link.afterGroupSend = (env) async {
      if (env.body != '{"retry":true}') return;
      await r.service.deliverInbound(
        InboundMessage(
          src: _id(2),
          provenance: SenderProvenance.sessionPeer,
          payload: WireEnvelope.ack(env.frameId!).encode(),
        ),
      );
    };
    now = now.add(const Duration(seconds: 21));
    await r.service.debugFlushOutboxFrames();
    await _until(() async => (await r.store.pendingOutboxFrames()).length == 1);
    expect(await r.store.pendingOutboxFrames(), hasLength(1));
    expect(
      r.link.sent.where((env) => env.body == '{"retry":true}'),
      hasLength(1),
    );
    final drained = Completer<void>();
    r.link.afterGroupSend = (env) async {
      if (env.body == '{"barrier":true}') drained.complete();
    };
    await r.service.sendGroupSnapshot(
      _id(2),
      'ab' * 32,
      '{"barrier":true}',
      awaitInitialSend: false,
    );
    r.link.release.complete();
    await drained.future.timeout(const Duration(seconds: 2));
    expect(
      r.link.sent.where((env) => env.body == '{"retry":true}'),
      hasLength(1),
    );
  });

  for (final chunked in [false, true]) {
    test(
      'another accepted peer cannot cancel queued work (chunked=$chunked)',
      () async {
        final r = await _rig();
        await r.store.upsertContact(
          Contact(nodeId: _id(3), status: ContactStatus.accepted),
        );
        await r.service.sendGroupSnapshot(
          _id(2),
          'ab' * 32,
          '{"held":true}',
          awaitInitialSend: false,
        );
        await r.link.entered.future;
        await r.service.sendGroupSnapshot(
          _id(2),
          'ab' * 32,
          jsonEncode({'queued': 'x' * (chunked ? 7000 : 10)}),
          awaitInitialSend: false,
        );
        final rows = await r.store.pendingOutboxFrames();
        final queued = rows
            .where((row) => row.frameId != rows.first.frameId)
            .toList();
        final ackId = chunked
            ? 'grpa:${parseGroupEntryChunk(WireEnvelope.decode(queued.first.wire).body).transferId}'
            : queued.single.frameId;
        await r.service.deliverInbound(
          InboundMessage(
            src: _id(3),
            provenance: SenderProvenance.sessionPeer,
            payload: WireEnvelope.ack(ackId).encode(),
          ),
        );
        expect(await r.store.pendingOutboxFrames(), hasLength(rows.length));
        final drained = Completer<void>();
        r.link.afterGroupSend = (env) async {
          if (env.frameId == queued.last.frameId) drained.complete();
        };
        r.link.release.complete();
        await drained.future.timeout(const Duration(seconds: 2));
        expect(
          r.link.sent.map((env) => env.frameId).toSet(),
          rows.map((row) => row.frameId).toSet(),
        );
      },
    );
  }

  test(
    'slice ACK skips only its waiting attempt and retains the full durable copy',
    () async {
      var now = DateTime.now();
      final r = await _rig(now: () => now);
      await r.service.sendGroupSnapshot(
        _id(2),
        'ab' * 32,
        '{"held":true}',
        awaitInitialSend: false,
      );
      await r.link.entered.future;
      await r.service.sendGroupSnapshot(
        _id(2),
        'ab' * 32,
        jsonEncode({'queued': 'x' * 7000}),
        awaitInitialSend: false,
      );
      final rows = await r.store.pendingOutboxFrames();
      final chunks = rows
          .where((row) => row.frameId.startsWith('grpc:'))
          .toList();
      await r.service.deliverInbound(
        InboundMessage(
          src: _id(2),
          provenance: SenderProvenance.sessionPeer,
          payload: WireEnvelope.ack(chunks.first.frameId).encode(),
        ),
      );
      // A legacy slice ACK does not prove durable apply of the whole bundle.
      expect(await r.store.pendingOutboxFrames(), hasLength(rows.length));
      final drained = Completer<void>();
      r.link.afterGroupSend = (env) async {
        if (env.frameId == chunks.last.frameId) drained.complete();
      };
      r.link.release.complete();
      await drained.future.timeout(const Duration(seconds: 2));
      expect(
        r.link.sent.any((env) => env.frameId == chunks.first.frameId),
        isFalse,
      );
      r.link.afterGroupSend = null;
      now = now.add(const Duration(seconds: 21));
      await r.service.debugFlushOutboxFrames();
      expect(
        r.link.sent.any((env) => env.frameId == chunks.first.frameId),
        isTrue,
      );
      expect(await r.store.pendingOutboxFrames(), hasLength(rows.length));
    },
  );

  test('transfer cancellation waits for durable atomic retirement', () async {
    final store = _DeferredBatchRetirement(FakeHvContainer().passwordOpener);
    final r = await _rig(supplied: store);
    addTearDown(() {
      if (!store.release.isCompleted) store.release.complete();
    });
    await r.service.sendGroupSnapshot(
      _id(2),
      'ab' * 32,
      '{"held":true}',
      awaitInitialSend: false,
    );
    await r.link.entered.future;
    await r.service.sendGroupSnapshot(
      _id(2),
      'ab' * 32,
      jsonEncode({'queued': 'x' * 7000}),
      awaitInitialSend: false,
    );
    final rows = await store.pendingOutboxFrames();
    final chunks = rows
        .where((row) => row.frameId.startsWith('grpc:'))
        .toList();
    final tid = parseGroupEntryChunk(
      WireEnvelope.decode(chunks.first.wire).body,
    ).transferId;
    final ack = r.service.deliverInbound(
      InboundMessage(
        src: _id(2),
        provenance: SenderProvenance.sessionPeer,
        payload: WireEnvelope.ack('grpa:$tid').encode(),
      ),
    );
    await store.entered.future;
    expect(await store.pendingOutboxFrames(), hasLength(rows.length));
    final drained = Completer<void>();
    r.link.afterGroupSend = (env) async {
      if (env.frameId == chunks.last.frameId) drained.complete();
    };
    r.link.release.complete();
    await drained.future.timeout(const Duration(seconds: 2));
    expect(r.link.sent, hasLength(rows.length));
    store.release.complete();
    await ack;
    expect(await store.pendingOutboxFrames(), hasLength(1));
  });

  test('repeated pending snapshots share one initial attempt', () async {
    final r = await _rig();
    for (var i = 0; i < 10; i++) {
      await r.service.sendGroupSnapshot(
        _id(2),
        'ab' * 32,
        '{"same":true}',
        awaitInitialSend: false,
      );
    }
    await r.link.entered.future;
    expect(await r.store.pendingOutboxFrames(), hasLength(1));
    expect(r.link.maxActive, 1);
    r.link.release.complete();
    await _until(() async => r.link.sent.isNotEmpty);
    expect(r.link.sent, hasLength(1));
  });

  test(
    'count pressure retains every response and bounded retry recovers overflow',
    () async {
      var now = DateTime.now();
      final r = await _rig(now: () => now);
      for (var i = 0; i < 150; i++) {
        await r.service.sendGroupSnapshot(
          _id(2),
          'ab' * 32,
          '{"fixture":$i}',
          awaitInitialSend: false,
        );
      }
      expect(await r.store.pendingOutboxFrames(), hasLength(150));
      expect(r.link.maxActive, 1);
      r.link.release.complete();
      await _until(() async => r.link.sent.length >= 128);
      expect(r.link.sent, hasLength(128));
      now = now.add(const Duration(seconds: 21));
      for (var i = 0; i < 10; i++) {
        await r.service.debugFlushOutboxFrames();
      }
      expect(r.link.sent.map((w) => w.frameId).toSet(), hasLength(150));
      expect(
        await r.store.pendingOutboxFrames(),
        hasLength(150),
        reason: 'transport admission alone is not a receiver ACK',
      );
    },
  );

  test(
    'shutdown joins the active send and restart recovers waiting responses',
    () async {
      final backing = FakeHvContainer();
      final r = await _rig(
        supplied: HiddenVolumeStorage(backing.passwordOpener),
      );
      for (var i = 0; i < 6; i++) {
        await r.service.sendGroupSnapshot(
          _id(2),
          'ab' * 32,
          '{"fixture":$i}',
          awaitInitialSend: false,
        );
      }
      await r.link.entered.future;
      var closed = false;
      final close = r.service.dispose().then((_) => closed = true);
      await Future<void>.delayed(Duration.zero);
      expect(closed, isFalse);
      r.link.release.complete();
      await close;
      expect(r.link.sent, hasLength(1));
      await r.store.close();
      final recovered = HiddenVolumeStorage(backing.passwordOpener);
      await recovered.open(password: 'fixture', createIfMissing: false);
      final link = _Link()..hold = false;
      final service = MessagingService(link, recovered);
      try {
        expect(await recovered.pendingOutboxFrames(), hasLength(6));
        await service.debugFlushOutboxFrames();
        expect(link.sent.map((e) => e.frameId).toSet(), hasLength(6));
      } finally {
        await service.dispose();
        await link.dispose();
        await recovered.close();
      }
    },
  );

  for (final chunked in [false, true]) {
    test(
      'a failed durable response never starts a live send or retires its request (chunked=$chunked)',
      () async {
        final r = await _rig(
          supplied: _FailedOutbox(FakeHvContainer().passwordOpener),
        );
        r.service.onGroupEntry = (_, _) async {
          await r.service.sendGroupSnapshot(
            _id(2),
            'ab' * 32,
            jsonEncode({'g': [], 'filler': 'x' * (chunked ? 9000 : 10)}),
            awaitInitialSend: false,
          );
          return true;
        };
        await r.service.deliverInbound(
          InboundMessage(
            src: _id(2),
            provenance: SenderProvenance.sessionPeer,
            payload: WireEnvelope.groupEntry(
              '{"sreq":1}',
            ).withFrameId('request').encode(),
          ),
        );
        expect(r.link.entered.isCompleted, isFalse);
        expect(r.link.acknowledgements, isEmpty);
      },
    );
  }

  for (final wait in [false, true]) {
    test(
      'group rebinding during initial route preparation (wait=$wait)',
      () async {
        final r = await _rig();
        r.link.hold = false;
        final prepared = Completer<void>();
        r.service.prepareDirectRoute = (_) {
          r.service.prepareDirectRoute = null;
          r.service.onGroupEntry = (_, _) async => true;
          prepared.complete();
        };
        for (final name in ['obsolete', 'current']) {
          await r.service.sendGroupSnapshot(
            _id(2),
            'ab' * 32,
            jsonEncode({'fixture': name}),
            awaitInitialSend: wait,
          );
          await prepared.future.timeout(const Duration(seconds: 2));
        }
        await _until(
          () async => r.link.sent.any((w) => w.body.contains('current')),
        );
        expect(r.link.sent.map((w) => jsonDecode(w.body)['fixture']), [
          'current',
        ]);
        expect(await r.store.pendingOutboxFrames(), hasLength(2));
      },
    );
  }

  test(
    'queued source work cannot run in a replacement group context',
    () async {
      final r = await _rig();
      await r.service.sendGroupSnapshot(
        _id(2),
        'ab' * 32,
        '{"fixture":"active"}',
        awaitInitialSend: false,
      );
      await r.link.entered.future;
      await r.service.sendGroupSnapshot(
        _id(2),
        'ab' * 32,
        '{"fixture":"obsolete"}',
        awaitInitialSend: false,
      );
      r.service.onGroupEntry = (_, _) async => true;
      await r.service.sendGroupSnapshot(
        _id(2),
        'ab' * 32,
        '{"fixture":"replacement"}',
        awaitInitialSend: false,
      );
      r.link.release.complete();
      await _until(
        () async => r.link.sent.any((w) => w.body.contains('replacement')),
      );
      expect(r.link.sent.map((w) => jsonDecode(w.body)['fixture']), [
        'active',
        'replacement',
      ]);
      expect(await r.store.pendingOutboxFrames(), hasLength(3));
    },
  );

  test(
    'payload byte pressure bounds initial work without dropping durable rows',
    () async {
      final r = await _rig();
      for (var i = 0; i < 100; i++) {
        await r.service.sendGroupSnapshot(
          _id(2),
          'ab' * 32,
          jsonEncode({'fixture': i, 'padding': 'x' * 1800}),
          awaitInitialSend: false,
        );
      }
      expect(await r.store.pendingOutboxFrames(), hasLength(200));
      expect(r.link.maxActive, 1);
      r.link.release.complete();
      // This fake's sends complete with microtasks; let their drain finish.
      await Future<void>.delayed(Duration.zero);
      expect(
        r.link.sent.length,
        allOf(greaterThan(1), lessThan(128)),
        reason: 'the byte budget must bind before the 128-job count ceiling',
      );
      expect(await r.store.pendingOutboxFrames(), hasLength(200));
    },
  );

  test('a retry rechecks the group binding at transport handoff', () async {
    var now = DateTime.now();
    final r = await _rig(now: () => now);
    r.link
      ..hold = false
      ..failGroups = true;
    await r.service.sendGroupSnapshot(_id(2), 'ab' * 32, '{}');
    r.link.failGroups = false;
    var prepared = false;
    r.service.prepareDirectRoute = (_) {
      r.service.prepareDirectRoute = null;
      r.service.onGroupEntry = (_, _) async => true;
      prepared = true;
    };
    now = now.add(const Duration(seconds: 21));
    await r.service.debugFlushOutboxFrames();
    expect(prepared, isTrue);
    expect(r.link.sent, isEmpty);
    expect(await r.store.pendingOutboxFrames(), hasLength(1));
    now = now.add(const Duration(minutes: 2));
    await r.service.debugFlushOutboxFrames();
    expect(r.link.sent, hasLength(1));
  });

  test('initial transport failure leaves a complete durable retry', () async {
    var now = DateTime.now();
    final r = await _rig(now: () => now);
    r.link
      ..hold = false
      ..failGroups = true;
    await r.service.sendGroupSnapshot(
      _id(2),
      'ab' * 32,
      '{}',
      awaitInitialSend: false,
    );
    await Future<void>.delayed(Duration.zero);
    expect(await r.store.pendingOutboxFrames(), hasLength(1));
    expect(r.link.sent, isEmpty);
    r.link.failGroups = false;
    now = now.add(const Duration(seconds: 21));
    await r.service.debugFlushOutboxFrames();
    expect(r.link.sent, hasLength(1));
  });

  test(
    'a stalled destination does not park another groups recipient',
    () async {
      final r = await _rig();
      final other = _id(3);
      await r.store.upsertContact(
        Contact(nodeId: other, status: ContactStatus.accepted),
      );
      await r.service.sendGroupSnapshot(
        _id(2),
        'ab' * 32,
        '{"fixture":"held"}',
        awaitInitialSend: false,
      );
      await r.link.entered.future;
      await r.service.sendGroupSnapshot(
        _id(2),
        'ab' * 32,
        '{"fixture":"same lane"}',
        awaitInitialSend: false,
      );
      await r.service.sendGroupSnapshot(
        other,
        'ab' * 32,
        '{"fixture":"healthy"}',
        awaitInitialSend: false,
      );
      await _until(
        () async => r.link.sent.any((w) => w.body.contains('healthy')),
      );
      expect(r.link.sent.map((w) => jsonDecode(w.body)['fixture']), [
        'healthy',
      ]);
      expect(r.link.maxActive, 2);
    },
  );
}
