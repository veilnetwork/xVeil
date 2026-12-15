import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

import '../../core/continuous_elapsed_clock.dart';
import '../../core/ids.dart';
import '../../crypto/blake3.dart';
import '../../domain/device_link.dart';
import 'device_pairing_lan.dart';
export 'device_pairing_lan.dart' show DevicePairingSend, PairingChannel;

typedef DevicePairingSign =
    Future<({Uint8List publicKey, Uint8List signature})> Function(Uint8List);
final _hex = RegExp(r'^[0-9a-f]{64}$');

/// Authorization to accept exactly the token confirmed by the issuing device.
final class OnlineDeviceLinkGrant {
  OnlineDeviceLinkGrant._(this.token, this._recipient, this._elapsed);

  final DeviceLinkToken token;
  final NodeId _recipient;
  final Duration Function() _elapsed;

  bool permits(DeviceLinkToken candidate, NodeId? recipient) =>
      identical(candidate, token) &&
      recipient == _recipient &&
      _elapsed() < const Duration(minutes: 2);
}

final class OnlineDeviceLinkUnavailable implements Exception {
  const OnlineDeviceLinkUnavailable({this.expired = false});

  final bool expired;
}

/// One live offer and one in-flight request per identity session. Traffic is
/// ephemeral. Native carrier attribution is not used as a signature.
final class DevicePairingOverlay {
  DevicePairingOverlay({
    required this._sign,
    required this._send,
    Duration Function() Function()? startElapsed,
    this.requestTimeout = const Duration(seconds: 35),
    this.retryInterval = const Duration(seconds: 5),
  }) : _startElapsed = startElapsed ?? startContinuousElapsedClock;

  static const offerLifetime = Duration(minutes: 30);
  final DevicePairingSign _sign;
  final DevicePairingSend _send;
  final Duration Function() Function() _startElapsed;
  final Duration requestTimeout;
  final Duration retryInterval;
  late final pairing = PairingChannel(_send);
  _IssuedOffer? _issued;
  _PendingRequest? _pending;
  bool _closed = false;

  static String _digest(DeviceLinkToken token) =>
      crypto.sha256.convert(utf8.encode(token.toUri())).toString();

  void Function() offer(DeviceLinkToken token, Uint8List recipientKey) {
    final offer = token.onlineOffer;
    if (_closed ||
        offer == null ||
        offer.sourceDevice != token.sourceDevice ||
        recipientKey.length != 32 ||
        NodeId(blake3Hash(recipientKey)) != offer.recipient) {
      throw StateError('invalid online pairing offer');
    }
    final issued = _IssuedOffer(
      _digest(token),
      offer.sourceDevice,
      Uint8List.fromList(recipientKey),
      _startElapsed(),
    );
    _issued = issued;
    return () {
      if (identical(_issued, issued)) _issued = null;
    };
  }

  Future<OnlineDeviceLinkGrant> confirm(
    DeviceLinkToken token, {
    required NodeId recipient,
    required NodeId replyTo,
  }) async {
    final offer = token.onlineOffer;
    if (_closed ||
        _pending != null ||
        offer == null ||
        offer.recipient != recipient ||
        offer.sourceDevice != token.sourceDevice) {
      throw const OnlineDeviceLinkUnavailable();
    }
    final random = Random.secure();
    final challenge = hexOfBytes(
      Uint8List.fromList(List.generate(32, (_) => random.nextInt(256))),
    );
    final request = _FreshnessFrame('ask', _digest(token), challenge, replyTo);
    final pending = _PendingRequest(request, token, _startElapsed());
    _pending = pending;
    bool current() =>
        !_closed &&
        identical(_pending, pending) &&
        !pending.answer.isCompleted &&
        pending.elapsed() < requestTimeout;
    Timer? retry;
    try {
      final signed = await _sign(request.canonical).timeout(requestTimeout);
      if (!current() || NodeId(blake3Hash(signed.publicKey)) != recipient) {
        throw const OnlineDeviceLinkUnavailable();
      }
      final wire = request.encode(signed.signature);
      var sending = false;
      Future<void> send() async {
        if (!current() || sending) return;
        sending = true;
        try {
          await _send(
            token.source,
            wire,
            replyId: 0,
            wantReply: true,
            current: current,
          );
        } catch (_) {
          // A transient path failure can recover during this same challenge.
        } finally {
          sending = false;
        }
      }

      unawaited(send());
      retry = Timer.periodic(retryInterval, (_) => unawaited(send()));
      final remaining = requestTimeout - pending.elapsed();
      if (remaining <= Duration.zero) throw const OnlineDeviceLinkUnavailable();
      final accepted = await pending.answer.future.timeout(remaining);
      if (_closed ||
          !identical(_pending, pending) ||
          pending.elapsed() >= requestTimeout) {
        throw const OnlineDeviceLinkUnavailable();
      }
      if (!accepted) throw const OnlineDeviceLinkUnavailable(expired: true);
      return OnlineDeviceLinkGrant._(token, recipient, _startElapsed());
    } on TimeoutException {
      throw const OnlineDeviceLinkUnavailable();
    } finally {
      retry?.cancel();
      if (identical(_pending, pending)) _pending = null;
    }
  }

  void cancel(DeviceLinkToken token) {
    final pending = _pending;
    if (pending == null || !identical(pending.token, token)) return;
    _pending = null;
    if (!pending.answer.isCompleted) pending.answer.complete(false);
  }

  Future<void> receive(String body, {required int replyId}) async {
    if (_closed) return;
    if (body.startsWith(PairingChannel.prefix)) {
      await pairing.receive(body, replyId);
      return;
    }
    if (_issued == null && _pending == null) return;
    final decoded = _FreshnessFrame.parse(body);
    if (decoded == null) return;
    final (frame, signature) = decoded;
    try {
      if (frame.kind == 'ask') {
        await _answer(frame, signature, replyId);
      } else {
        final pending = _pending;
        if (pending == null ||
            pending.answer.isCompleted ||
            pending.elapsed() >= requestTimeout ||
            !frame.matches(pending.frame)) {
          return;
        }
        final key = pending.token.onlineOffer!.sourcePublicKey;
        if (await frame.verifies(signature, key) &&
            identical(_pending, pending) &&
            !pending.answer.isCompleted) {
          pending.answer.complete(frame.kind == 'grant');
        }
      }
    } catch (_) {
      // Bad signatures and undeliverable replies have no local side effect.
    }
  }

  Future<void> _answer(
    _FreshnessFrame frame,
    Uint8List signature,
    int replyId,
  ) async {
    final issued = _issued;
    if (issued == null || issued.digest != frame.digest || issued.answering) {
      return;
    }
    issued.answering = true;
    bool current() => !_closed && identical(_issued, issued);
    try {
      if (!await frame.verifies(signature, issued.recipientKey) || !current()) {
        return;
      }
      final granted = issued.elapsed() < offerLifetime;
      final reply = _FreshnessFrame(
        granted ? 'grant' : 'expired',
        frame.digest,
        frame.challenge,
        frame.replyTo,
      );
      final signed = await _sign(reply.canonical);
      bool canSend() =>
          current() && (!granted || issued.elapsed() < offerLifetime);
      if (!canSend() ||
          NodeId(blake3Hash(signed.publicKey)) != issued.sourceDevice) {
        return;
      }
      await _send(
        frame.replyTo,
        reply.encode(signed.signature),
        replyId: replyId,
        wantReply: false,
        current: canSend,
      );
    } finally {
      issued.answering = false;
    }
  }

  void close() {
    _closed = true;
    pairing.close();
    _issued = null;
    final pending = _pending;
    _pending = null;
    if (pending != null && !pending.answer.isCompleted) {
      pending.answer.complete(false);
    }
  }
}

final class _IssuedOffer {
  _IssuedOffer(this.digest, this.sourceDevice, this.recipientKey, this.elapsed);
  final String digest;
  final NodeId sourceDevice;
  final Uint8List recipientKey;
  final Duration Function() elapsed;
  bool answering = false;
}

final class _PendingRequest {
  _PendingRequest(this.frame, this.token, this.elapsed);
  final _FreshnessFrame frame;
  final DeviceLinkToken token;
  final Duration Function() elapsed;
  final answer = Completer<bool>();
}

final class _FreshnessFrame {
  const _FreshnessFrame(this.kind, this.digest, this.challenge, this.replyTo);
  final String kind;
  final String digest;
  final String challenge;
  final NodeId replyTo;

  Uint8List get canonical => Uint8List.fromList(
    utf8.encode(
      jsonEncode([
        'xveil.device-link.online.v1',
        kind,
        digest,
        challenge,
        replyTo.hex,
      ]),
    ),
  );

  bool matches(_FreshnessFrame request) =>
      digest == request.digest &&
      challenge == request.challenge &&
      replyTo == request.replyTo;

  String encode(Uint8List signature) => jsonEncode([
    kind,
    digest,
    challenge,
    replyTo.hex,
    base64Encode(signature),
  ]);

  Future<bool> verifies(Uint8List signature, Uint8List publicKey) =>
      Ed25519().verify(
        canonical,
        signature: Signature(
          signature,
          publicKey: SimplePublicKey(publicKey, type: KeyPairType.ed25519),
        ),
      );

  static (_FreshnessFrame, Uint8List)? parse(String body) {
    if (body.length > 384) return null;
    try {
      final list = jsonDecode(body);
      if (list is! List ||
          list.length != 5 ||
          list.any((field) => field is! String)) {
        return null;
      }
      final [kind, digest, challenge, route, signature] = list.cast<String>();
      if ((kind != 'ask' && kind != 'grant' && kind != 'expired') ||
          !_hex.hasMatch(digest) ||
          !_hex.hasMatch(challenge) ||
          !_hex.hasMatch(route) ||
          signature.length != 88) {
        return null;
      }
      final bytes = base64Decode(signature);
      return bytes.length == 64
          ? (
              _FreshnessFrame(kind, digest, challenge, NodeId.fromHex(route)),
              bytes,
            )
          : null;
    } catch (_) {
      return null;
    }
  }
}
