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
    Future<void> waitFor(String file) async {
      final flag = File('$dir/$file');
      while (!await flag.exists()) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }

    final accepts = StreamIterator(server);
    Future<Socket> connect() async {
      if (!dial) {
        check(
          await accepts.moveNext().timeout(const Duration(seconds: 25)),
          'accept',
        );
        return accepts.current;
      }
      final localUri = Uri.parse(
        BootstrapInvite.parse(await live.forDial(uri)).transport!,
      );
      return Socket.connect(InternetAddress.loopbackIPv6, localUri.port);
    }

    var read = 0;
    Future<void> transfer(Socket stream, int end) async {
      final start = read;
      final chunks = StreamIterator(stream);
      while (await chunks.moveNext().timeout(const Duration(seconds: 25))) {
        for (final byte in chunks.current) {
          check(byte == ((read * 13 + (read >> 17)) & 255), 'data');
          read++;
        }
        if (read >= end) break;
      }
      check(read == end, 'size');
      stream.add(
        Uint8List.fromList(
          List.generate(
            end - start,
            (i) => ((start + i) * 17 + 3 + ((start + i) >> 16)) & 255,
          ),
        ),
      );
      await stream.flush();
    }

    await waitFor('go');
    final first = await connect();
    await transfer(first, 256 * 1024);
    final down = live.connectivity.firstWhere((v) => !v);
    await report('partial');
    await down.timeout(const Duration(seconds: 30));
    first.destroy();
    check(!live.listener.canAdvertise && !await dialAllowed(), 'offline');
    final up = live.connectivity.firstWhere((v) => v);
    await report('offline', {'pid': workerPid});

    // Keep the worker's pinned uplink unchanged. After the host removes
    // adb reverse, carry the same peering connection over the phone's Wi-Fi.
    const wifi = String.fromEnvironment('PROBE_WIFI');
    ServerSocket? bridge;
    if (wifi.isNotEmpty) {
      await waitFor('switch');
      const uplink = String.fromEnvironment('XVEIL_YGG_UPLINK');
      final usb = Uri.parse('tcp://$uplink');
      check(usb.host == '127.0.0.1', 'usb');
      final target = Uri.parse('tcp://$wifi');
      bridge = await ServerSocket.bind(InternetAddress.loopbackIPv4, usb.port);
      bridge.listen((local) async {
        Socket? remote;
        try {
          final link = remote = await Socket.connect(
            InternetAddress(target.host),
            target.port,
            timeout: const Duration(seconds: 5),
          );
          await Future.any([local.addStream(link), link.addStream(local)]);
        } catch (_) {
          // A retry can arrive while the isolated neighbour is still paused.
        } finally {
          remote?.destroy();
          local.destroy();
        }
      });
      await report('bridged');
    }
    await up.timeout(const Duration(seconds: 40));
    check(live.listener.canAdvertise, 'reconnect');
    await report('restored', {
      'pid': workerPid,
      'address': Uri.parse(live.listener.transport).host,
    });
    await waitFor('resume');
    final stream = await connect();
    await transfer(stream, 1024 * 1024 + 17);
    await report('sent', {'pid': workerPid});
    await waitFor('close');
    stream.destroy();
    await accepts.cancel();
    await server.close();
    await live.revokeDevice(invite.nodeId);
    check(!await dialAllowed(), 'revoked dial');
    check(!passiveAllowed(), 'revoked listener');
    await live.close();
    check(!live.listener.canAdvertise && !live.running, 'close');
    await report('reopening');
    await store.putSetting(kP2PGlobalPolicySettingKey, 'denied');
    check(await boot() == null, 'denied reopen');
    await store.putSetting(kP2PGlobalPolicySettingKey, 'contacts');
    node = await boot();
    final reopened = node;
    if (reopened == null) throw StateError('reopen');
    // ignore: invalid_use_of_visible_for_testing_member
    final nextPid = reopened.pid;
    check(nextPid != workerPid, 'new process');
    check(
      reopened.publicKey == live.publicKey &&
          reopened.listener.transport == live.listener.transport,
      'profile identity',
    );
    reopened.bindDevice(NodeId(Uint8List(32)));
    if (!reopened.listener.canAdvertise) {
      await reopened.connectivity
          .firstWhere((v) => v)
          .timeout(const Duration(seconds: 25));
    }
    final freshPort = RegExp(
      r'\[::1\]:(\d+)',
    ).firstMatch(reopened.listener.config)![1]!;
    final fresh = 'tcp://[::1]:$freshPort';
    check(
      reopened.describeTransport(invite.nodeId, fresh) == fresh,
      'stale listener',
    );
    var denied = false;
    try {
      await reopened.forDial(uri);
    } on StateError {
      denied = true;
    }
    check(denied, 'stale dial');
    await reopened.close();
    await bridge?.close();
    await report('passed', {'pid': workerPid, 'reopenedPid': nextPid});
  } catch (e) {
    await node?.close();
    await report('failed', {
      'at': state.value,
      'error': e.runtimeType.toString(),
    });
  }
}
