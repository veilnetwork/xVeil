import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/crypto/blake3.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/device_link_invite.dart';
import 'package:xveil/data/transport/device_pairing_overlay.dart';
import 'package:xveil/data/transport/device_pairing_lan.dart';
import 'package:xveil/domain/device_pairing.dart';
import 'package:xveil/domain/device_link.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/loopback_transport.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/state/messaging.dart';

class _Peer extends LoopbackTransport implements RelayRetryTransport {
  _Peer(this.id) : super(localNodeId: id);
  final NodeId id;
  late _Peer other;
  final inbox = StreamController<InboundMessage>.broadcast();
  int relayed = 0;
  @override
  Stream<InboundMessage> messages() => inbox.stream;
  @override
  Future<void> send(
    NodeId dst,
    Uint8List payload, {
    bool anonymous = false,
  }) async {
    // Drop the direct route without returning an error.
  }
  @override
  Future<void> sendRetryViaRelay(NodeId dst, Uint8List payload) async {
    expect(dst, other.id);
    expect(
      payload.length,
      lessThanOrEqualTo(RelayRetryTransport.maxPayloadBytes),
    );
    relayed++;
    other.inbox.add(InboundMessage(src: id, payload: payload));
  }

  @override
  Future<void> dispose() async {
    await inbox.close();
    await super.dispose();
  }
}

final class _Device {
  _Device(this.keys, this.publicKey);

  final SimpleKeyPair keys;
  final Uint8List publicKey;

  NodeId get id => NodeId(blake3Hash(publicKey));

  static Future<_Device> create(int seed) async {
    final keys = await Ed25519().newKeyPairFromSeed(Uint8List(32)..[0] = seed);
    final public = await keys.extractPublicKey();
    return _Device(keys, Uint8List.fromList(public.bytes));
  }

  Future<({Uint8List publicKey, Uint8List signature})> sign(
    Uint8List bytes,
  ) async {
    final signed = await Ed25519().sign(bytes, keyPair: keys);
    return (publicKey: publicKey, signature: Uint8List.fromList(signed.bytes));
  }
}

void main() {
  late _Device issuer;
  late _Device receiver;
  late DeviceLinkToken offeredToken;
  late DeviceLinkToken receivedToken;
  late Duration uptime;
  late DevicePairingOverlay origin;
  late DevicePairingOverlay target;
  late bool reachesOrigin;
  late String? recordedReply;
  late Completer<void> asked;

  setUp(() async {
    issuer = await _Device.create(1);
    receiver = await _Device.create(2);
    final invite = BootstrapInvite(
      publicKey: issuer.publicKey,
      nonce: Uint8List(8),
    );
    offeredToken = DeviceLinkToken(
      groupId: NodeId(Uint8List(32)..[0] = 3),
      source: invite.nodeId,
      manifestHash: Uint8List(32),
      sourceInvite: invite,
      expiresAtMs: 1,
      sourceDevice: issuer.id,
      onlineOffer: OnlineDeviceLinkOffer.create(issuer.publicKey, receiver.id),
    );
    receivedToken = DeviceLinkToken.parse(offeredToken.toUri());
    uptime = Duration.zero;
    Duration Function() elapsed() {
      final then = uptime;
      return () => uptime - then;
    }

    reachesOrigin = true;
    recordedReply = null;
    asked = Completer<void>();
    origin = DevicePairingOverlay(
      sign: issuer.sign,
      startElapsed: elapsed,
      send:
          (
            destination,
            body, {
            required replyId,
            required wantReply,
            required current,
          }) async {
            expect(destination, receiver.id);
            expect(replyId, 17);
            expect(wantReply, isFalse);
            expect(current(), isTrue);
            recordedReply = body;
            await target.receive(body, replyId: 0);
          },
    );
    target = DevicePairingOverlay(
      sign: receiver.sign,
      startElapsed: elapsed,
      requestTimeout: const Duration(seconds: 2),
      send:
          (
            destination,
            body, {
            required replyId,
            required wantReply,
            required current,
          }) async {
            expect(destination, issuer.id);
            expect(wantReply, isTrue);
            expect(current(), isTrue);
            if (!asked.isCompleted) asked.complete();
            if (reachesOrigin) await origin.receive(body, replyId: 17);
          },
    );
    origin.offer(offeredToken, receiver.publicKey);
  });

  tearDown(() {
    origin.close();
    target.close();
  });

  DevicePairingCode qr() => DevicePairingCode.fresh(
    offeredToken.sourceInvite,
    offeredToken.sourceInvite,
    hosts: const [],
    port: 0,
    supportsOverlay: true,
  );

  test(
    'one QR without LAN handles approval and issuer proof via Veil',
    () async {
      final code = qr();
      final scanned = DevicePairingCode.parse(code.toUri());
      expect(scanned.hosts, isEmpty);
      expect(scanned.supportsOverlay, isTrue);
      expect(
        () => DevicePairingCode.parse(code.toUri().replaceAll('&o=1', '')),
        throwsFormatException,
      );
      var approved = false;
      origin.pairing.listen(code, (raw) async {
        final request = jsonDecode(raw);
        expect(request['id'], receiver.id.hex);
        return jsonEncode(
          approved
              ? {'k': 'token', 'value': offeredToken.toUri()}
              : {'k': 'pending'},
        );
      });
      final invite = DeviceLinkInvite(
        device: BootstrapInvite(
          publicKey: receiver.publicKey,
          nonce: Uint8List(8),
        ),
      );
      final pending = await DevicePairingLanClient.requestLink(
        scanned,
        identity: receiver.id,
        invite: invite,
        channel: target.pairing,
      );
      expect(pending.kind, 'pending');
      expect(pending.grant, isNull);
      approved = true;
      final result = await DevicePairingLanClient.requestLink(
        scanned,
        identity: receiver.id,
        invite: invite,
        channel: target.pairing,
      );
      expect(result.token, offeredToken.toUri());
      expect(result.grant!.permits(result.grant!.token, receiver.id), isTrue);
      expect(result.grant!.permits(result.grant!.token, issuer.id), isFalse);
    },
  );

  test('a reachable LAN wins without publishing a request to Veil', () async {
    final code = qr();
    final server = await DevicePairingLanServer.start(
      code.ticket,
      (_) async => 'local',
      bindAddress: InternetAddress.loopbackIPv4,
    );
    addTearDown(server.close);
    final endpoint = code.atEndpoint(
      hosts: server.boundHosts,
      port: server.port,
    );
    expect(
      await DevicePairingLanClient.exchange(
        endpoint,
        jsonEncode({'k': 'request', 'id': receiver.id.hex}),
        channel: target.pairing,
      ),
      'local',
    );
    expect(asked.isCompleted, isFalse);
  });

  test(
    'post-restart ready goes to the physical issuer, not our shared identity',
    () async {
      final device = await _Device.create(9);
      final code = DevicePairingCode.fresh(
        BootstrapInvite(publicKey: device.publicKey, nonce: Uint8List(8)),
        offeredToken.sourceInvite,
        hosts: const [],
        port: 0,
        supportsOverlay: true,
      );
      final seen = <NodeId>[];
      late PairingChannel source, sink;
      source = PairingChannel((
        dst,
        body, {
        required replyId,
        required wantReply,
        required current,
      }) async {
        await sink.receive(body, 0);
      });
      sink = PairingChannel((
        dst,
        body, {
        required replyId,
        required wantReply,
        required current,
      }) async {
        seen.add(dst);
        await source.receive(body, 0);
      });
      source.listen(code, (_) async => 'ack');
      for (final kind in ['request', 'ready', 'failed']) {
        expect(
          await sink.exchange(
            code,
            jsonEncode({
              'k': kind,
              'id': receiver.id.hex,
              'device': receiver.id.hex,
            }),
          ),
          'ack',
        );
      }
      expect(seen, [issuer.id, device.id, device.id]);
      source.close();
      sink.close();
    },
  );

  test(
    'lost direct request retries over relay and a large token uses bounded frames',
    () async {
      final code = qr();
      final payload = 'x' * 22000;
      var dropped = false;
      var responses = 0;
      late PairingChannel source, sink;
      source = PairingChannel((
        dst,
        body, {
        required replyId,
        required wantReply,
        required current,
      }) async {
        expect(body.length, lessThan(3500));
        expect(dst, receiver.id);
        if (responses++ == 0) expect(PairingChannel.relayRetry(body), isTrue);
        await sink.receive(body, 0);
      });
      sink = PairingChannel((
        dst,
        body, {
        required replyId,
        required wantReply,
        required current,
      }) async {
        if (!dropped) {
          dropped = true;
          return;
        }
        await source.receive(body, 0);
      });
      source.listen(code, (_) async => payload);
      final raw = jsonEncode({'k': 'request', 'id': receiver.id.hex});
      expect(await sink.exchange(code, raw), payload);
      expect(responses, 10);
      source.close();
      sink.close();
    },
  );

  test(
    'stale LAN falls back, a replay cannot replace the next answer',
    () async {
      final code = qr().atEndpoint(hosts: ['127.0.0.1'], port: 1);
      var n = 0;
      origin.pairing.listen(code, (_) async => 'answer${++n}');
      final raw = jsonEncode({
        'k': 'ready',
        'id': receiver.id.hex,
        'device': receiver.id.hex,
      });
      expect(
        await DevicePairingLanClient.exchange(
          code,
          raw,
          fallback: () => target.pairing,
        ),
        'answer1',
      );
      reachesOrigin = false;
      final lateReply = recordedReply!;
      final result = target.pairing.exchange(code, raw);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await target.receive(lateReply, replyId: 0);
      target.close();
      await expectLater(result, throwsA(isA<OnlinePairingClosed>()));
    },
  );

  test(
    'two messaging services pair through the relay without prior contacts',
    () async {
      final a = _Peer(issuer.id), b = _Peer(receiver.id);
      a.other = b;
      b.other = a;
      Future<MessagingService> start(_Peer peer) async {
        final storage = HiddenVolumeStorage(
          ({required password, required create}) => FakeKvLogStore(),
        );
        await storage.open(password: 'test', createIfMissing: true);
        final service = MessagingService(peer, storage)..start();
        addTearDown(() async {
          await service.dispose();
          await peer.dispose();
          await storage.close();
        });
        return service;
      }

      final first = await start(a), second = await start(b);
      final code = qr();
      first.devicePairingOverlay.pairing.listen(code, (_) async => 'approved');
      final response = await second.devicePairingOverlay.pairing.exchange(
        DevicePairingCode.parse(code.toUri()),
        jsonEncode({'k': 'request', 'id': receiver.id.hex}),
      );
      expect(response, 'approved');
      expect(a.relayed, 1);
      expect(b.relayed, 1);
    },
  );

  Future<OnlineDeviceLinkGrant> confirm() => target.confirm(
    receivedToken,
    recipient: receiver.id,
    replyTo: receiver.id,
  );

  test(
    'manual token and capability round-trip without changing legacy parsing',
    () {
      final v2 = receivedToken.onlineOffer!;
      expect(v2.recipient, receiver.id);
      expect(v2.sourceDevice, issuer.id);
      expect(
        DeviceLinkToken.fromJson(offeredToken.toJson())?.toUri(),
        offeredToken.toUri(),
      );
      expect(
        DeviceLinkToken.fromJson({...offeredToken.toJson(), 'v': 1}),
        isNull,
      );
      expect(
        DeviceLinkToken.fromJson({
          ...offeredToken.toJson(),
          'sd': receiver.id.hex,
        }),
        isNull,
      );
      expect(
        () => DeviceLinkToken.parse(
          offeredToken.toUri().replaceFirst('v=2', 'v=1'),
        ),
        throwsFormatException,
      );
      final invite = DeviceLinkInvite(
        device: offeredToken.sourceInvite,
        supportsOnlineFreshness: true,
      );
      expect(
        DeviceLinkInvite.parse(invite.toUri()).supportsOnlineFreshness,
        isTrue,
      );
      expect(
        DeviceLinkInvite.parse(
          'veil:device?${invite.device.toUri().split('?').last}',
        ).supportsOnlineFreshness,
        isFalse,
      );
    },
  );

  test(
    'issuer grants a fresh challenge despite a long-past wall deadline',
    () async {
      expect(
        receivedToken.isExpired(DateTime.now().millisecondsSinceEpoch),
        isTrue,
      );
      final grant = await confirm();
      expect(grant.permits(receivedToken, receiver.id), isTrue);
      expect(grant.permits(receivedToken, issuer.id), isFalse);
      expect(grant.permits(offeredToken, receiver.id), isFalse);
      uptime += const Duration(minutes: 2);
      expect(grant.permits(receivedToken, receiver.id), isFalse);
    },
  );

  test('issuer rejects a request at the end of the elapsed lifetime', () async {
    uptime += DevicePairingOverlay.offerLifetime;
    await expectLater(
      confirm(),
      throwsA(
        isA<OnlineDeviceLinkUnavailable>().having(
          (error) => error.expired,
          'issuer confirmed expiry',
          isTrue,
        ),
      ),
    );
  });

  test('a previously signed grant does not answer a fresh challenge', () async {
    await confirm();
    final previous = recordedReply!;
    reachesOrigin = false;
    asked = Completer<void>();
    final waiting = confirm();
    final denied = expectLater(
      waiting,
      throwsA(
        isA<OnlineDeviceLinkUnavailable>().having(
          (error) => error.expired,
          'issuer confirmed expiry',
          isFalse,
        ),
      ),
    );
    await asked.future;
    await target.receive(previous, replyId: 0);
    target.cancel(receivedToken);
    await denied;
  });

  test('the invite cannot be used by a different physical device', () async {
    await expectLater(
      target.confirm(receivedToken, recipient: issuer.id, replyTo: issuer.id),
      throwsA(isA<OnlineDeviceLinkUnavailable>()),
    );
    expect(asked.isCompleted, isFalse);
  });
}
