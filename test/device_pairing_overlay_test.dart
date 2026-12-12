import 'dart:async';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/crypto/blake3.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/device_link_invite.dart';
import 'package:xveil/data/transport/device_pairing_overlay.dart';
import 'package:xveil/domain/device_link.dart';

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
