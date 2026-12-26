import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import '../../tool/stand_tls.dart';

/// Test-only TLS front end for a disposable nostr-rs-relay on loopback.
class AndroidNostrStand {
  AndroidNostrStand._(
    this.url,
    this.localUrl,
    this.pem,
    this._phone,
    this._port,
  );
  final Uri url;
  final Uri localUrl;
  final String pem;
  final String _phone;
  final int _port;
  bool _online = false;
  bool get online => _online;
  final _watchers = <WebSocket>{};
  int get openSubscriptions => _watchers.length;
  int liveReplies = 0;
  int endpointReads = 0;
  bool endpointReadsOnly = false;
  set online(bool value) {
    _online = value;
    if (!value) {
      for (final relay in _watchers.toList()) {
        relay.close().ignore();
      }
    }
  }

  bool stallNextWrite = false;
  int stalledWrites = 0;
  int unansweredReads = 0;
  int unansweredWrites = 0;
  int refused = 0;
  final refusedByLabel = <String, int>{};
  final acceptedByLabel = <String, int>{};
  int upgrades = 0;
  String? withheldLabel;
  int withheldReads = 0;
  final accepted = <String, Set<String>>{};

  static Future<AndroidNostrStand> start(
    InternetAddress address, {
    int? loopbackPort,
  }) async {
    if (loopbackPort != null) expect(address, InternetAddress.loopbackIPv4);
    final env = Platform.environment;
    final dir = await Directory.systemTemp.createTemp('xv-android-wss-');
    addTearDown(() => dir.delete(recursive: true));
    final key = '${dir.path}/stand.key';
    final cert = '${dir.path}/stand.pem';
    final made = await Process.run('openssl', [
      'req',
      '-x509',
      '-newkey',
      'rsa:2048',
      '-nodes',
      '-days',
      '1',
      '-subj',
      '/CN=localhost',
      '-addext',
      'subjectAltName=IP:${address.address},IP:127.0.0.1',
      '-keyout',
      key,
      '-out',
      cert,
    ]);
    expect(made.exitCode, 0, reason: made.stderr.toString());
    final context = SecurityContext()
      ..useCertificateChain(cert)
      ..usePrivateKey(key);
    final local = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      context,
    );
    addTearDown(() => local.close(force: true));
    final server = loopbackPort == null
        ? await HttpServer.bindSecure(address, 0, context)
        : local;
    if (server != local) addTearDown(() => server.close(force: true));
    final stand = AndroidNostrStand._(
      Uri.parse('wss://${address.address}:${server.port}'),
      Uri.parse('wss://127.0.0.1:${local.port}'),
      await File(cert).readAsString(),
      loopbackPort == null ? env['XV_ANDROID_IP']! : local.address.address,
      loopbackPort ?? int.parse(env['XV_ANDROID_NOSTR_PORT']!),
    );
    final previous = HttpOverrides.current;
    HttpOverrides.global = StandTrust(stand.pem, stand.localUrl);
    addTearDown(() => HttpOverrides.global = previous);
    if (server != local) server.listen(stand._serve);
    local.listen(stand._serve);
    // Fail before launching the phone if the Mac cannot reach its own
    // pinned loopback endpoint (e.g. a proxy or firewall intercepts WSS).
    final probe = await WebSocket.connect(
      stand.localUrl.toString(),
      customClient: HttpClient(),
    ).timeout(const Duration(seconds: 8));
    try {
      probe.add(
        jsonEncode([
          'REQ',
          'probe',
          {'limit': 1},
        ]),
      );
      expect(
        jsonDecode(
          await probe.first.timeout(const Duration(seconds: 8)) as String,
        ),
        ['EOSE', 'probe'],
      );
    } finally {
      await probe.close();
    }
    return stand;
  }

  Future<void> _serve(HttpRequest request) async {
    final source = request.connectionInfo?.remoteAddress.address;
    if ((source != _phone && source != localUrl.host) ||
        !WebSocketTransformer.isUpgradeRequest(request)) {
      request.response.statusCode = HttpStatus.forbidden;
      await request.response.close();
      return;
    }
    upgrades++;
    final socket = await WebSocketTransformer.upgrade(request);
    WebSocket? relay;
    try {
      // Consent or direct reachability can change during the TLS handshake.
      // The client may close without publishing anything after the upgrade.
      // Keep reading until the client closes. Cancelling after the first
      // frame hides the close handshake from the upstream subscription.
      final first = Completer<String?>();
      final disconnected = Completer<void>();
      void finish() {
        if (!first.isCompleted) first.complete(null);
        if (!disconnected.isCompleted) disconnected.complete();
      }
      socket.listen(
        (frame) {
          if (!first.isCompleted) first.complete(frame as String);
        },
        onDone: finish,
        onError: (Object _) => finish(),
        cancelOnError: true,
      );
      final frame = await first.future.timeout(const Duration(seconds: 8));
      if (frame == null) return;
      final msg = jsonDecode(frame) as List;
      if (endpointReadsOnly && msg.first == 'REQ' && msg[2]['limit'] != 8) {
        socket.add(jsonEncode(['EOSE', msg[1]]));
        return;
      }
      if (withheldLabel != null &&
          msg.first == 'REQ' &&
          msg[2]['#d'][0] == withheldLabel) {
        withheldReads++;
        socket.add(jsonEncode(['EOSE', msg[1]]));
        return;
      }
      if (!online) {
        if (msg.first == 'EVENT') {
          refused++;
          final label = msg[1]['tags'][0][1] as String;
          refusedByLabel.update(label, (n) => n + 1, ifAbsent: () => 1);
          socket.add(jsonEncode(['OK', msg[1]['id'], false, 'error: offline']));
        } else {
          socket.add(jsonEncode(['EOSE', msg[1]]));
        }
        return;
      }
      if (stallNextWrite && msg.first == 'EVENT') {
        stallNextWrite = false;
        // Simulate an unresponsive relay. No forwarding and no synthetic OK.
        await disconnected.future.timeout(const Duration(seconds: 12));
        stalledWrites++;
        return;
      }
      relay = await WebSocket.connect('ws://127.0.0.1:$_port/');
      relay.add(frame);
      if (msg.first == 'REQ' && msg[2]['limit'] == 8) {
        endpointReads++;
        // Keep forwarding fresh events after the stored batch ends.
        final upstream = relay;
        var live = false;
        _watchers.add(upstream);
        disconnected.future.then((_) => upstream.close()).ignore();
        try {
          await for (final reply in upstream.timeout(
            const Duration(seconds: 32),
            onTimeout: (sink) => sink.close(),
          )) {
            if (!online || socket.readyState != WebSocket.open) break;
            final packet = jsonDecode(reply as String) as List;
            if (packet.first == 'EOSE') live = true;
            if (live && packet.first == 'EVENT') liveReplies++;
            socket.add(reply);
            if (packet.first == 'CLOSED') break;
          }
        } finally {
          _watchers.remove(upstream);
        }
        return;
      }
      // A stalled upstream must look like an interrupted connection to the
      // client. Never fabricate EOSE or a successful write, or let a timeout
      // escape the asynchronous HTTP handler after the client disconnects.
      await for (final reply in relay.timeout(
        const Duration(seconds: 8),
        onTimeout: (sink) {
          if (msg.first == 'EVENT') {
            unansweredWrites++;
          } else {
            unansweredReads++;
          }
          sink.close();
        },
      )) {
        final packet = jsonDecode(reply as String) as List;
        if (packet.first == 'OK' && packet[2] == true) {
          expect(packet[1], msg[1]['id']);
          final label = msg[1]['tags'][0][1] as String;
          acceptedByLabel.update(label, (n) => n + 1, ifAbsent: () => 1);
          accepted.putIfAbsent(source!, () => {}).add(packet[1] as String);
        }
        socket.add(reply);
        if (packet.first != 'EVENT') break;
      }
    } finally {
      await relay?.close();
      await socket.close();
    }
  }

  void checkTraffic() {
    for (final ip in [_phone, localUrl.host]) {
      expect(accepted[ip]?.length ?? 0, greaterThanOrEqualTo(2));
    }
  }

  Future<int> prepareDirect(int port) async {
    final proxy = await ServerSocket.bind(url.host, 0);
    final sockets = <Socket>[];
    Future<void> close() async {
      await proxy.close();
      for (final socket in sockets) {
        socket.destroy();
      }
    }

    addTearDown(close);
    cut = close;
    proxy.listen((source) async {
      if (source.remoteAddress.address != _phone) {
        source.destroy();
        return;
      }
      final target = await Socket.connect(InternetAddress.loopbackIPv6, port);
      sockets.addAll([source, target]);
      source.listen(
        target.add,
        onError: (Object _) => target.destroy(),
        onDone: target.destroy,
      );
      target.listen(
        source.add,
        onError: (Object _) => source.destroy(),
        onDone: source.destroy,
      );
    });
    return proxy.port;
  }

  late Future<void> Function() cut;
}
