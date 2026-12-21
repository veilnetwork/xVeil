import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../../core/continuous_elapsed_clock.dart';
import '../../core/ids.dart';
import '../../domain/device_link.dart';
import '../../domain/device_pairing.dart';
import 'device_link_invite.dart';

const _maxPacketBytes = 40 * 1024;
final _cipher = Chacha20.poly1305Aead();
final _legacyAad = utf8.encode('xveil.device-pair.lan.v1');
final _requestAad = utf8.encode('xveil.device-pair.lan.v2.request');
final _responseLabel = utf8.encode('xveil.device-pair.lan.v2.response');
List<int> _responseAad(Uint8List request) => [
  ..._responseLabel,
  ...request.take(12),
];

Future<List<String>> localPairingAddresses() async {
  final interfaces = await NetworkInterface.list(
    includeLinkLocal: false,
    type: InternetAddressType.IPv4,
  );
  final addresses = <String>{};
  for (final interface in interfaces) {
    for (final address in interface.addresses) {
      final parts = address.address.split('.').map(int.tryParse).toList();
      if (parts.length != 4 || parts.any((part) => part == null)) continue;
      final a = parts[0]!, b = parts[1]!;
      if (a == 10 ||
          (a == 172 && b >= 16 && b <= 31) ||
          (a == 192 && b == 168)) {
        addresses.add(address.address);
      }
    }
  }
  return addresses.take(6).toList();
}

Future<Uint8List> _seal(String ticket, String plain, List<int> aad) async {
  final random = Random.secure();
  final nonce = List<int>.generate(12, (_) => random.nextInt(256));
  final box = await _cipher.encrypt(
    utf8.encode(plain),
    secretKey: SecretKey(NodeId.fromHex(ticket).bytes),
    nonce: nonce,
    aad: aad,
  );
  return Uint8List.fromList([...nonce, ...box.mac.bytes, ...box.cipherText]);
}

Future<String> _open(String ticket, Uint8List packet, List<int> aad) async {
  if (packet.length < 28 || packet.length > _maxPacketBytes) {
    throw const FormatException('invalid pairing packet');
  }
  try {
    final clear = await _cipher.decrypt(
      SecretBox(
        packet.sublist(28),
        nonce: packet.sublist(0, 12),
        mac: Mac(packet.sublist(12, 28)),
      ),
      secretKey: SecretKey(NodeId.fromHex(ticket).bytes),
      aad: aad,
    );
    return utf8.decode(clear);
  } on SecretBoxAuthenticationError {
    throw const FormatException('pairing authentication failed');
  }
}

Future<Uint8List> _readPacket(Socket socket) async {
  final complete = Completer<Uint8List>();
  final bytes = BytesBuilder(copy: false);
  late final StreamSubscription<Uint8List> subscription;
  subscription = socket.listen(
    (chunk) {
      if (complete.isCompleted) return;
      bytes.add(chunk);
      if (bytes.length < 4) return;
      final data = bytes.toBytes();
      final size = ByteData.sublistView(data, 0, 4).getUint32(0);
      if (size < 28 || size > _maxPacketBytes || data.length > size + 4) {
        complete.completeError(const FormatException('invalid pairing packet'));
        return;
      }
      if (data.length == size + 4) {
        complete.complete(Uint8List.sublistView(data, 4));
      }
    },
    onError: complete.completeError,
    onDone: () {
      if (!complete.isCompleted) {
        complete.completeError(
          const FormatException('pairing packet truncated'),
        );
      }
    },
  );
  try {
    return await complete.future;
  } finally {
    await subscription.cancel();
  }
}

Future<void> _writePacket(Socket socket, Uint8List packet) async {
  if (packet.length > _maxPacketBytes) {
    throw const FormatException('pairing packet too large');
  }
  final header = ByteData(4)..setUint32(0, packet.length);
  socket.add(header.buffer.asUint8List());
  socket.add(packet);
  await socket.flush();
}

/// A temporary encrypted local socket. It exists only while the desktop's
/// pairing sheet is open. Each connection carries one request and one reply.
bool isPairingLanAccessDenied(Object error) {
  if (error is! SocketException) return false;
  final code = error.osError?.errorCode;
  return Platform.isWindows
      ? code == 10013 || code == 5
      : code == 1 || code == 13;
}

class DevicePairingLanServer {
  DevicePairingLanServer._(this._servers, this._ticket, this._onRequest);

  final List<ServerSocket> _servers;
  final String _ticket;
  final Future<String> Function(String) _onRequest;
  final _sockets = <Socket>{};
  final _subscriptions = <StreamSubscription<Socket>>[];
  int get port => _servers.first.port;
  List<String> get boundHosts =>
      List.unmodifiable(_servers.map((server) => server.address.address));

  static Future<DevicePairingLanServer> start(
    String ticket,
    Future<String> Function(String) onRequest, {
    InternetAddress? bindAddress,
    List<InternetAddress>? bindAddresses,
  }) async {
    if (bindAddress != null && bindAddresses != null) {
      throw ArgumentError('choose one bind address option');
    }
    final addresses =
        bindAddresses ??
        (bindAddress != null
            ? [bindAddress]
            : (await localPairingAddresses())
                  .map(InternetAddress.new)
                  .toList());
    if (addresses.isEmpty ||
        addresses.any(
          (a) =>
              a.isMulticast ||
              a.address == InternetAddress.anyIPv4.address ||
              a.address == InternetAddress.anyIPv6.address,
        )) {
      throw ArgumentError('pairing requires explicit local interfaces');
    }
    final servers = <ServerSocket>[];
    try {
      SocketException? lastBindError;
      for (final address in addresses.toSet()) {
        try {
          servers.add(
            await ServerSocket.bind(
              address,
              servers.isEmpty ? 0 : servers.first.port,
            ),
          );
        } on SocketException catch (error) {
          // VPNs/adapters can disappear after interface discovery. Retain
          // reachable listeners and advertise only their bound addresses.
          if (lastBindError == null || isPairingLanAccessDenied(error)) {
            lastBindError = error;
          }
        }
      }
      if (servers.isEmpty) {
        throw lastBindError ?? StateError('no reachable pairing interface');
      }
      final session = DevicePairingLanServer._(servers, ticket, onRequest);
      for (final server in servers) {
        session._subscriptions.add(server.listen(session._handle));
      }
      return session;
    } catch (_) {
      for (final server in servers) {
        await server.close();
      }
      rethrow;
    }
  }

  void _handle(Socket socket) {
    if (_sockets.length >= 4) {
      socket.destroy();
      return;
    }
    _sockets.add(socket);
    unawaited(() async {
      try {
        final packet = await _readPacket(
          socket,
        ).timeout(const Duration(seconds: 10));
        String request;
        var aad = _responseAad(packet);
        try {
          request = await _open(_ticket, packet, _requestAad);
        } on FormatException {
          // A v1 peer can still use the calendar-based ceremony.
          request = await _open(_ticket, packet, _legacyAad);
          aad = _legacyAad;
        }
        final response = await _onRequest(request);
        await _writePacket(socket, await _seal(_ticket, response, aad));
      } catch (_) {
        // A wrong key, malformed or stalled connection learns nothing.
      } finally {
        _sockets.remove(socket);
        try {
          await socket.close();
        } catch (_) {
          socket.destroy();
        }
      }
    }());
  }

  Future<void> close() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    for (final socket in _sockets.toList()) {
      socket.destroy();
    }
    _sockets.clear();
    for (final server in _servers) {
      await server.close();
    }
  }
}

/// A v2 response authenticated against a fresh request nonce and addressed to
/// this particular joining device. A pasted token cannot create a grant.
final class LanDeviceLinkGrant {
  LanDeviceLinkGrant._(this.token, this._recipient, this._elapsed);

  final DeviceLinkToken token;
  final NodeId _recipient;
  final Duration Function() _elapsed;

  bool permits(DeviceLinkToken candidate, NodeId? recipient) =>
      identical(candidate, token) &&
      recipient == _recipient &&
      _elapsed() < const Duration(minutes: 2);
}

class DevicePairingLanClient {
  static Future<({String kind, String? token, LanDeviceLinkGrant? grant})>
  requestLink(
    DevicePairingCode code, {
    required NodeId identity,
    required DeviceLinkInvite invite,
    PairingChannel? channel,
  }) async {
    final request = jsonEncode({
      'k': 'request',
      'id': identity.hex,
      'invite': invite.toUri(),
    });
    final raw = await exchange(code, request, channel: channel);
    final reply = jsonDecode(raw) as Map<String, dynamic>;
    final kind = reply['k'] as String;
    final value = reply['value'];
    if (kind != 'token' || value is! String) {
      return (kind: kind, token: null, grant: null);
    }
    if (!code.requiresLiveProof) {
      return (kind: kind, token: value, grant: null);
    }
    final token = DeviceLinkToken.parse(value);
    if (token.source != code.identity ||
        token.sourceDevice != code.device.nodeId) {
      throw const FormatException('pairing source mismatch');
    }
    return (
      kind: kind,
      token: value,
      grant: LanDeviceLinkGrant._(
        token,
        invite.nodeId,
        startContinuousElapsedClock(),
      ),
    );
  }

  static Future<String> exchange(
    DevicePairingCode code,
    String request, {
    PairingChannel? channel,
    PairingChannel Function()? fallback,
  }) async {
    assert(channel == null || fallback == null);
    if (!code.supportsOverlay || (channel == null && fallback == null)) {
      return _local(code, request);
    }
    if (code.hosts.isNotEmpty) {
      try {
        return await _local(code, request).timeout(const Duration(seconds: 3));
      } catch (_) {
        // A private address in the QR may belong to another LAN. Only an
        // authenticated response counts. The source handles retries idempotently.
      }
    }
    // A restart may retire the original provider scope. Resolve the live
    // overlay only when the authenticated LAN exchange actually needs it.
    return (channel ?? fallback!()).exchange(code, request);
  }

  static Future<String> _local(DevicePairingCode code, String request) async {
    final elapsed = startContinuousElapsedClock();
    final hosts = code.hosts.toSet();
    if (hosts.isEmpty || hosts.length > 6) {
      throw StateError('invalid pairing endpoint count');
    }
    SocketException? accessDenied;
    final packet = await _seal(
      code.ticket,
      request,
      code.requiresLiveProof ? _requestAad : _legacyAad,
    );
    final aad = code.requiresLiveProof ? _responseAad(packet) : _legacyAad;
    final result = Completer<String>();
    final connections = <ConnectionTask<Socket>>{};
    final sockets = <Socket>{};
    var remaining = hosts.length;
    var finished = false;

    Future<void> tryHost(String host) async {
      ConnectionTask<Socket>? connection;
      Socket? socket;
      var connectTimedOut = false;
      try {
        connection = await Socket.startConnect(host, code.port);
        connections.add(connection);
        if (finished) connection.cancel();
        socket = await connection.socket
            .then((connected) {
              if (finished || connectTimedOut) {
                connected.destroy();
                throw const SocketException('pairing attempt cancelled');
              }
              return connected;
            })
            .timeout(
              const Duration(seconds: 3),
              onTimeout: () {
                connectTimedOut = true;
                connection?.cancel();
                throw TimeoutException('pairing connection timed out');
              },
            );
        if (finished) return;
        sockets.add(socket);
        await _writePacket(socket, packet);
        final response = await _readPacket(
          socket,
        ).timeout(const Duration(seconds: 12));
        final clear = await _open(code.ticket, response, aad);
        if (elapsed() >= const Duration(seconds: 20)) {
          throw TimeoutException('pairing response no longer fresh');
        }
        if (!result.isCompleted) result.complete(clear);
      } catch (error) {
        if (error is SocketException && isPairingLanAccessDenied(error)) {
          accessDenied = error;
        }
      } finally {
        connection?.cancel();
        connections.remove(connection);
        socket?.destroy();
        sockets.remove(socket);
        if (--remaining == 0 && !result.isCompleted) {
          result.completeError(
            accessDenied ?? StateError('pairing peer unreachable'),
          );
        }
      }
    }

    try {
      // QR codes carry at most six explicit local interfaces. A stale/VPN
      // endpoint must not hold a working one behind its response timeout.
      // Requests/ready notifications are idempotent at the ceremony owner.
      for (final host in hosts) {
        unawaited(tryHost(host));
      }
      return await result.future;
    } finally {
      finished = true;
      for (final connection in connections) {
        connection.cancel();
      }
      for (final socket in sockets) {
        socket.destroy();
      }
    }
  }
}

typedef DevicePairingSend =
    Future<void> Function(
      NodeId destination,
      String body, {
      required int replyId,
      required bool wantReply,
      required bool Function() current,
    });

/// One encrypted QR exchange per session. The ticket stays off the wire.
/// A single-use reply block is preferred. Without one, only a ticket-
/// authenticated request can name the return address.
final class PairingChannel {
  PairingChannel(this._send);
  final DevicePairingSend _send;
  static const prefix = 'qr1:';
  static bool relayRetry(String body) =>
      body.startsWith('${prefix}Q') || body.startsWith('${prefix}R');
  // Leave room for base64, AEAD and the wire envelope below 4096 bytes.
  static const _part = 2200;

  static final _ask = utf8.encode('xveil.device-pair.overlay.request.v1');
  static List<int> _reply(Uint8List request) => [
    ...utf8.encode('xveil.device-pair.overlay.response.v1'),
    ...request.take(12),
  ];
  DevicePairingCode? _issuer;
  Future<String> Function(String)? _handler;
  Future<void> Function(Uint8List)? _answer;
  Completer<String>? _waiting;
  bool _closed = false;
  bool _responding = false;

  void Function() listen(
    DevicePairingCode code,
    Future<String> Function(String) handler,
  ) {
    if (_closed || !code.supportsOverlay || code.expired) {
      throw StateError('inactive pairing');
    }
    _issuer = code;
    _handler = handler;
    return () {
      if (!identical(_issuer, code)) return;
      _issuer = null;
      _handler = null;
    };
  }

  Future<String> exchange(DevicePairingCode code, String request) async {
    if (_closed || !code.supportsOverlay || _waiting != null) {
      throw StateError('unavailable pairing');
    }
    final fields = jsonDecode(request) as Map<String, dynamic>;
    // Before adoption only the identity has a published certificate. After
    // restart, that address is our own: use the issuer's sibling inbox.
    final destination = fields['k'] == 'request'
        ? code.identity
        : code.device.nodeId;
    final elapsed = startContinuousElapsedClock();
    final result = StringBuffer();
    while (result.length <= _maxPacketBytes) {
      final packet = await _seal(
        code.ticket,
        '${result.length}:$request',
        _ask,
      );
      if (_closed ||
          packet.length > _part ||
          elapsed() >= const Duration(seconds: 30)) {
        throw StateError('inactive pairing request');
      }
      final reply = await _roundTrip(code, destination, packet);
      if (reply.isEmpty ||
          reply.length > _part + 1 ||
          result.length + reply.length - 1 > _maxPacketBytes ||
          elapsed() >= const Duration(seconds: 30)) {
        throw const FormatException('invalid pairing response');
      }
      result.write(reply.substring(1));
      if (reply[0] == '0') return result.toString();
      if (reply[0] != '1' || reply.length != _part + 1) {
        throw const FormatException('invalid pairing segment');
      }
    }
    throw const FormatException('oversized pairing response');
  }

  Future<String> _roundTrip(
    DevicePairingCode code,
    NodeId destination,
    Uint8List packet,
  ) async {
    final waiting = Completer<String>();
    _waiting = waiting;
    bool current() =>
        !_closed && identical(_waiting, waiting) && !waiting.isCompleted;
    _answer = (bytes) async {
      final reply = await _open(code.ticket, bytes, _reply(packet));
      if (current()) waiting.complete(reply);
    };
    Future<void> send(String kind) async {
      if (!current()) return;
      try {
        await _send(
          destination,
          '$prefix$kind${base64Url.encode(packet)}',
          replyId: 0,
          wantReply: true,
          current: current,
        );
      } catch (error) {
        if (kind == 'Q' && current()) waiting.completeError(error);
      }
    }

    // A native send may complete even when the path silently drops it.
    final retry = Timer(const Duration(seconds: 2), () => unawaited(send('Q')));
    try {
      unawaited(send('q'));
      return await waiting.future.timeout(const Duration(seconds: 12));
    } finally {
      retry.cancel();
      _waiting = null;
      _answer = null;
    }
  }

  Future<void> receive(String body, int replyId) async {
    if (_closed || body.length > 3500) return;
    try {
      if (body.startsWith('${prefix}r') || body.startsWith('${prefix}R')) {
        await _answer?.call(
          base64Url.decode(body.substring(prefix.length + 1)),
        );
        return;
      }
      final code = _issuer;
      final handler = _handler;
      if (code == null ||
          handler == null ||
          _responding ||
          !(body.startsWith('${prefix}q') || body.startsWith('${prefix}Q'))) {
        return;
      }
      _responding = true;
      bool current() => !_closed && identical(code, _issuer);
      try {
        final bytes = base64Url.decode(body.substring(prefix.length + 1));
        final clear = await _open(code.ticket, bytes, _ask);
        if (!current()) return;
        final split = clear.indexOf(':');
        final offset = int.parse(clear.substring(0, split));
        if (offset < 0 || offset > _maxPacketBytes || offset % _part != 0) {
          return;
        }
        final request = clear.substring(split + 1);
        final fields = jsonDecode(request) as Map<String, dynamic>;
        final joining = fields['k'] == 'request';
        if (joining && code.expired) return;
        final requester = NodeId.fromHex(
          fields[joining ? 'id' : 'device'] as String,
        );
        final response = await handler(request);
        // Tokens are ASCII URIs. The approved token stays fixed while the
        // target pulls consecutive slices, each bound to its fresh nonce.
        if (offset >= response.length || response.length > _maxPacketBytes) {
          return;
        }
        final more = response.length > offset + _part;
        final part = more
            ? '1${response.substring(offset, offset + _part)}'
            : '0${response.substring(offset)}';
        final packet = await _seal(code.ticket, part, _reply(bytes));
        if (!current() || packet.length > _maxPacketBytes) return;
        await _send(
          requester,
          '$prefix${relayRetry(body) ? 'R' : 'r'}${base64Url.encode(packet)}',
          replyId: replyId,
          wantReply: false,
          current: current,
        ).timeout(const Duration(seconds: 10));
      } finally {
        _responding = false;
      }
    } catch (_) {
      // Invalid, unsolicited and stale frames cannot advance the ceremony.
    }
  }

  void close() {
    _closed = true;
    _issuer = null;
    _handler = null;
    final pending = _waiting;
    if (_answer != null && pending != null && !pending.isCompleted) {
      pending.completeError(const OnlinePairingClosed());
    }
  }
}

final class OnlinePairingClosed implements Exception {
  const OnlinePairingClosed();
}
