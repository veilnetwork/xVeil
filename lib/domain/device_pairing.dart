import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import '../core/continuous_elapsed_clock.dart';
import '../core/ids.dart';
import '../data/transport/bootstrap_invite.dart';

/// Six digits the person compares on both screens before the source signs a
/// device key. A substituted phone key changes this code.
String devicePairingSafetyCode(String ticket, NodeId device) {
  final digest = crypto.sha256
      .convert(utf8.encode('$ticket:${device.hex}'))
      .bytes;
  final number = ((digest[0] << 16) | (digest[1] << 8) | digest[2]) % 1000000;
  return number.toString().padLeft(6, '0');
}

/// The source may send its pinned group snapshot only after the joining node
/// has restarted under the admitted identity. A fixed delay cannot establish
/// that ordering on a slow phone.
Future<bool> signalPairingReadyAfterRestart({
  required Future<bool> Function() restart,
  required Future<void> Function() signalReady,
}) async {
  try {
    if (!await restart()) return false;
  } catch (_) {
    return false;
  }
  await signalReady();
  return true;
}

/// One QR from the existing device. Recovery material and identity snapshots
/// never enter the QR; its random key encrypts a short-lived exchange over LAN or Veil.
class DevicePairingCode {
  DevicePairingCode({
    required this.device,
    required this.source,
    required this.ticket,
    required this.expiresAt,
    required this.hosts,
    required this.port,
  }) : supportsOverlay = false,
       requiresLiveProof = false,
       _elapsed = null;

  DevicePairingCode._(
    this._elapsed, {
    required this.device,
    required this.source,
    required this.ticket,
    required this.expiresAt,
    required this.hosts,
    required this.port,
    required this.requiresLiveProof,
    required this.supportsOverlay,
  });

  static const scheme = 'veil:pair?';
  static const lifetime = Duration(minutes: 10);
  final BootstrapInvite device;
  final BootstrapInvite source;
  NodeId get identity => source.nodeId;
  final String ticket;
  final int expiresAt;
  final List<String> hosts;
  final int port;
  final bool requiresLiveProof;
  final bool supportsOverlay;
  final Duration Function()? _elapsed;

  factory DevicePairingCode.fresh(
    BootstrapInvite device,
    BootstrapInvite source, {
    required List<String> hosts,
    required int port,
    bool supportsOverlay = false,
    DateTime Function()? wallClock,
    Duration Function()? elapsedClock,
  }) {
    final elapsed = elapsedClock ?? startContinuousElapsedClock();
    final random = Random.secure();
    final bytes = Uint8List.fromList(
      List.generate(32, (_) => random.nextInt(256)),
    );
    return DevicePairingCode._(
      elapsed,
      device: device,
      source: source,
      ticket: bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
      expiresAt: (wallClock ?? DateTime.now)()
          .add(lifetime)
          .millisecondsSinceEpoch,
      hosts: List.unmodifiable(hosts),
      port: port,
      requiresLiveProof: true,
      supportsOverlay: supportsOverlay,
    );
  }

  DevicePairingCode atEndpoint({
    required List<String> hosts,
    required int port,
  }) => DevicePairingCode._(
    _elapsed,
    device: device,
    source: source,
    ticket: ticket,
    expiresAt: expiresAt,
    hosts: List.unmodifiable(hosts),
    port: port,
    requiresLiveProof: requiresLiveProof,
    supportsOverlay: supportsOverlay,
  );

  // Only the issuer can age a v2 QR. A receiver must challenge the issuer.
  bool get expired => _elapsed != null
      ? _elapsed() >= lifetime
      : !requiresLiveProof &&
            DateTime.now().millisecondsSinceEpoch >= expiresAt;

  String toUri() =>
      '$scheme'
      'd=${base64Url.encode(utf8.encode(device.toUri()))}&'
      's=${base64Url.encode(utf8.encode(source.toUri()))}&'
      't=$ticket&e=$expiresAt&p=$port&h=${hosts.join(',')}'
      '${requiresLiveProof ? '&v=2' : ''}${supportsOverlay ? '&o=1' : ''}';

  static DevicePairingCode parse(String text) {
    if (text.length > 2953 || !text.startsWith(scheme)) {
      throw const FormatException('not a device pairing code');
    }
    final params = Uri.parse(text).queryParameters;
    final version = params['v'];
    if (version != null && version != '2') {
      throw const FormatException('invalid pairing version');
    }
    final live = version == '2';
    final ticket = params['t'] ?? '';
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(ticket)) {
      throw const FormatException('invalid pairing ticket');
    }
    final expiry = int.tryParse(params['e'] ?? '');
    if (expiry == null ||
        expiry < -8640000000000000 ||
        expiry > 8640000000000000 ||
        (!live &&
            (expiry < 0 ||
                expiry >
                    DateTime.now()
                        .add(const Duration(minutes: 11))
                        .millisecondsSinceEpoch))) {
      throw const FormatException('invalid pairing expiry');
    }
    final port = int.tryParse(params['p'] ?? '');
    final overlay = live && params['o'] == '1';
    final remoteOnly = overlay && port == 0 && params['h'] == '';
    if (port == null || (!remoteOnly && port < 1) || port > 65535) {
      throw const FormatException('invalid pairing port');
    }
    final hosts = remoteOnly ? <String>[] : (params['h'] ?? '').split(',');
    if (hosts.length > 6 || hosts.any((host) => !_privateIpv4(host))) {
      throw const FormatException('invalid pairing hosts');
    }
    final device = BootstrapInvite.parse(
      utf8.decode(base64Url.decode(base64Url.normalize(params['d'] ?? ''))),
    );
    final source = BootstrapInvite.parse(
      utf8.decode(base64Url.decode(base64Url.normalize(params['s'] ?? ''))),
    );
    return DevicePairingCode._(
      null,
      device: device,
      source: source,
      ticket: ticket,
      expiresAt: expiry,
      hosts: List.unmodifiable(hosts),
      port: port,
      requiresLiveProof: live,
      supportsOverlay: overlay,
    );
  }

  static bool _privateIpv4(String host) {
    if (InternetAddress.tryParse(host)?.type != InternetAddressType.IPv4) {
      return false;
    }
    final parts = host.split('.').map(int.tryParse).toList();
    if (parts.length != 4 || parts.any((part) => part == null)) return false;
    final a = parts[0]!, b = parts[1]!;
    return a == 10 ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168);
  }
}
