// Isolated Android worker test. Uses synthetic session data and a fixture
// invitation supplied by the stand, without the Veil or Nostr layers.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/embedded_yggdrasil.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/domain/p2p_policy.dart';
import '../../test/support/fake_setting_storage.dart';

void check(bool value, String stage) {
  if (!value) throw StateError(stage);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kDebugMode || !Platform.isAndroid) return;
  final dir = await const MethodChannel(
    'xveil/mesh_probe',
  ).invokeMethod<String>('dir');
  if (dir == null ||
      !RegExp(r'/network\.veil\.qa\.meshprobe[0-9]+/files$').hasMatch(dir)) {
    return;
  }
  final state = ValueNotifier('starting');
  runApp(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: ValueListenableBuilder(
            valueListenable: state,
            builder: (_, text, _) =>
                Text('xVeil · Yggdrasil\n$text', textAlign: TextAlign.center),
          ),
        ),
      ),
    ),
  );
  Future<void> report(
    String stage, [
    Map<String, Object> values = const {},
  ]) async {
    state.value = stage;
    final tmp = File('$dir/state.new');
    await tmp.writeAsString(
      jsonEncode({'stage': stage, ...values}),
      flush: true,
    );
    await tmp.rename('$dir/state');
  }

  EmbeddedYggdrasil? node;
  try {
    await report('locating');
    final path = await EmbeddedYggdrasil.bundledWorker();
    check(path != null, 'package');
    final store = FakeSettingStorage();
    Future<EmbeddedYggdrasil?> boot() => EmbeddedYggdrasil.start(
      profile: store,
      anonymous: false,
      lanListen: true,
      executable: path,
    );
    check(await boot() == null, 'default');
    await store.putSetting(yggdrasilSetting, '1');
    await store.putSetting(kP2PGlobalPolicySettingKey, 'denied');
    check(await boot() == null, 'permission');
    await store.putSetting(kP2PGlobalPolicySettingKey, 'contacts');
    await report('starting');
    node = await boot();
    final live = node;
    if (live == null) throw StateError('launch');
    // This diagnostic app verifies OS process exit from the host.
    // ignore: invalid_use_of_visible_for_testing_member
    final workerPid = live.pid;
    live.bindDevice(NodeId(Uint8List(32)));
    await report('connecting', {'pid': workerPid});
    if (!live.listener.canAdvertise) {
      await live.connectivity
          .firstWhere((v) => v)
          .timeout(const Duration(seconds: 25));
    }
    final local = int.parse(
      RegExp(r'\[::1\]:(\d+)').firstMatch(live.listener.config)![1]!,
    );
    final server = await ServerSocket.bind(
      InternetAddress.loopbackIPv6,
      local,
      v6Only: true,
    );
    final invite = BootstrapInvite(
      publicKey: Uint8List(32)..first = 1,
      nonce: Uint8List(8),
      transport: const String.fromEnvironment('PROBE_PEER'),
    );
    final uri = invite.toUri();
    Future<bool> dialAllowed() async {
      try {
        await live.forDial(uri);
        return true;
      } on StateError {
        return false;
      }
    }

    final loopback = 'tcp://[::1]:$local';
    bool passiveAllowed() =>
        live.describeTransport(invite.nodeId, loopback) == invite.transport;

    await live.acceptSignedEndpoint(invite, invite.nodeId, () async => false);
    check(!passiveAllowed(), 'denied listener');
    check(!await dialAllowed(), 'denied dial');
    await live.acceptSignedEndpoint(invite, invite.nodeId, () async => true);
    final dial = await dialAllowed();
    check(passiveAllowed() != dial, 'route direction');
    await report('ready', {
      'address': Uri.parse(live.listener.transport).host,
      'dial': dial,
      'pid': workerPid,
    });
    await live.connectivity
        .firstWhere((v) => !v)
        .timeout(const Duration(seconds: 30));
    check(!live.listener.canAdvertise && !await dialAllowed(), 'offline');
    await report('offline', {'pid': workerPid});
    await live.connectivity
        .firstWhere((v) => v)
        .timeout(const Duration(seconds: 30));
    check(live.listener.canAdvertise, 'reconnect');
    await report('restored', {'pid': workerPid});
    final go = File('$dir/go');
    while (!await go.exists()) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final Socket stream;
    if (dial) {
      final localUri = Uri.parse(
        BootstrapInvite.parse(await live.forDial(uri)).transport!,
      );
      stream = await Socket.connect(
        InternetAddress.loopbackIPv6,
        localUri.port,
      );
    } else {
      stream = await server.first.timeout(const Duration(seconds: 20));
    }
    await report('transfer', {'pid': workerPid});
    const count = 1024 * 1024 + 17;
    var read = 0;
    final chunks = StreamIterator(stream);
    while (await chunks.moveNext().timeout(const Duration(seconds: 15))) {
      for (final byte in chunks.current) {
        check(byte == ((read * 13 + (read >> 17)) & 255), 'data');
        read++;
      }
      if (read >= count) break;
    }
    check(read == count, 'size');
    stream.add(
      Uint8List.fromList(List.generate(count, (i) => (i * 17 + 3) & 255)),
    );
    await stream.flush();
    await report('sent', {'pid': workerPid});
    while (!await File('$dir/close').exists()) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await chunks.cancel();
    stream.destroy();
    await server.close();
    await live.revokeDevice(invite.nodeId);
    check(!await dialAllowed(), 'revoked dial');
    check(!passiveAllowed(), 'revoked listener');
    await live.close();
    check(!live.listener.canAdvertise && !live.running, 'close');
    await report('passed', {'pid': workerPid});
  } catch (e) {
    await node?.close();
    await report('failed', {
      'at': state.value,
      'error': e.runtimeType.toString(),
    });
  }
}
