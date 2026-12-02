import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/node_probe.dart';
import 'package:xveil/data/node/veil_node.dart';

void main() {
  test('reports reachable for an open port', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final result = await probeTcp('127.0.0.1', server.port);
    expect(result, ProbeResult.reachable);
  });

  test('reports unreachable for a closed port (fast)', () async {
    // Bind then immediately release to get a port nothing listens on.
    final tmp = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = tmp.port;
    await tmp.close();
    final result = await probeTcp(
      '127.0.0.1',
      port,
      timeout: const Duration(seconds: 2),
    );
    expect(result, ProbeResult.unreachable);
  });

  test('never throws on a bogus host', () async {
    final result = await probeTcp(
      'this.host.does.not.exist.invalid',
      22,
      timeout: const Duration(seconds: 2),
    );
    expect(result, ProbeResult.unreachable);
  });

  test(
    'veil readiness rejects unrelated listeners with stale sidecars',
    () async {
      final dir = await Directory.systemTemp.createTemp('xveil-probe-');
      addTearDown(() => dir.delete(recursive: true));
      final anchor = '${dir.path}/ipc.anchor';
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final connections = server.listen((socket) => socket.destroy());
      addTearDown(connections.cancel);

      expect(await veilSocketProbe(anchor)(), isFalse);
      final port = File('${dir.path}/ipc.port');
      await port.writeAsString('${server.port}');
      expect(await veilSocketProbe(anchor)(), isFalse);
      await File(
        '${dir.path}/ipc.token',
      ).writeAsString(List.filled(32, '00').join());
      expect(await veilSocketProbe(anchor)(), isFalse);
      await port.writeAsString('broken port');
      expect(await veilSocketProbe(anchor)(), isFalse);
      await port.writeAsString('${server.port}');
      await server.close();
      expect(await veilSocketProbe(anchor)(), isFalse);
    },
  );
}
