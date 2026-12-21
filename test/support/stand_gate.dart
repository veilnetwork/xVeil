import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

// A local TCP path with independent failure and recovery controls.
// Keep the registered endpoint stable while a route is unavailable.
class StandGate {
  StandGate(this.server, this.destination, this.targetHost, this.sourceHost);

  final ServerSocket server;
  final int destination;
  final InternetAddress targetHost;
  final InternetAddress? sourceHost;
  int refused = 0;
  // Includes protocol overhead and retries in the dialer → listener direction.
  int forwardedBytes = 0;
  final links = <Socket>{};
  bool _closed = false;
  int get port => server.port;

  static Future<StandGate> open(
    int destination, {
    InternetAddress? targetHost,
    InternetAddress? bind,
    InternetAddress? sourceHost,
  }) async {
    if (bind != null && !bind.isLoopback && sourceHost == null) {
      throw ArgumentError('A LAN gate requires an explicit source address');
    }
    final server = await ServerSocket.bind(
      bind ?? InternetAddress.loopbackIPv6,
      0,
    );
    final gate = StandGate(
      server,
      destination,
      targetHost ?? InternetAddress.loopbackIPv6,
      sourceHost,
    );
    addTearDown(() async {
      gate.cut();
      await server.close();
    });
    server.listen(gate._connect);
    return gate;
  }

  void cut() {
    _closed = true;
    for (final socket in links.toList()) {
      socket.destroy();
    }
  }

  void resume() => _closed = false;

  Future<void> _connect(Socket source) async {
    if (sourceHost != null && source.remoteAddress != sourceHost) {
      source.destroy();
      return;
    }
    if (_closed) {
      refused++;
      source.destroy();
      return;
    }
    links.add(source);
    try {
      final target = await Socket.connect(targetHost, destination);
      links.add(target);
      try {
        if (_closed) return;
        Future<void> forward(Socket src, Socket dst) async {
          try {
            if (identical(src, source)) {
              await dst.addStream(
                src.map((bytes) {
                  forwardedBytes += bytes.length;
                  return bytes;
                }),
              );
            } else {
              await dst.addStream(src);
            }
          } finally {
            src.destroy();
            dst.destroy();
          }
        }

        await Future.wait([forward(source, target), forward(target, source)]);
      } finally {
        target.destroy();
        links.remove(target);
      }
    } on SocketException {
      // The target may be stopped or a test may have cut a live socket.
    } finally {
      source.destroy();
      links.remove(source);
    }
  }
}
