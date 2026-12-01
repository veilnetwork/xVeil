import 'dart:io';

import '../transport/bootstrap_invite.dart';
import 'node_probe.dart';
import 'process_launcher.dart';
import 'subprocess_node_controller.dart';

/// Args to run a veil node in the foreground against [configPath].
List<String> veilNodeRunArgs(String configPath) => [
  '-c',
  configPath,
  'node',
  'run',
  '--foreground',
];

/// Checks that the app IPC endpoint accepts a connection. The app client
/// performs its authenticated handshake when it connects.
Future<bool> Function() veilSocketProbe(String appSocketPath) {
  return () async {
    const timeout = Duration(seconds: 1);
    try {
      final parent = File(appSocketPath).parent;
      final portFile = File('${parent.path}/ipc.port');
      if (await portFile.exists() &&
          await File('${parent.path}/ipc.token').exists()) {
        // A crash can leave both sidecars behind after the listener has gone.
        final port = int.tryParse(
          (await portFile.readAsString()).trim(),
          radix: 10,
        );
        if (port == null || port < 1 || port > 65535) return false;
        return await probeTcp('127.0.0.1', port, timeout: timeout) ==
            ProbeResult.reachable;
      }
      if (!await File(appSocketPath).exists()) return false;
      final s = await Socket.connect(
        InternetAddress(appSocketPath, type: InternetAddressType.unix),
        0,
        timeout: timeout,
      );
      s.destroy();
      return true;
    } catch (_) {
      return false;
    }
  };
}

/// SubprocessNodeController that runs `veil-cli node run` against an existing
/// (already initialised, ipc-enabled) config, reporting connected once the app
/// socket answers.
SubprocessNodeController veilSubprocessController({
  required String veilCliPath,
  required String configPath,
  required String appSocketPath,
  ProcessLauncher launcher = const IoProcessLauncher(),
}) {
  return SubprocessNodeController(
    executable: veilCliPath,
    args: veilNodeRunArgs(configPath),
    readinessProbe: veilSocketProbe(appSocketPath),
    launcher: launcher,
  );
}

/// Ensures a runnable veil config exists at [configPath] with the app IPC
/// socket enabled and a listener (required for the bidirectional session
/// veil's directional dedup needs — see BootstrapInvite). Returns the app
/// socket path. On first run this MINES a fresh identity (>=24-bit PoW — can
/// take minutes), so call it from the identity-creation flow, not on every
/// launch. Idempotent thereafter.
Future<String> ensureVeilConfig({
  required String veilCliPath,
  required String configPath,
  String? appSocketPath,
  String listenTransport = 'tcp://127.0.0.1:9000',
}) async {
  final socket = appSocketPath ?? '${File(configPath).parent.path}/app.sock';
  if (!await File(configPath).exists()) {
    final init = await Process.run(veilCliPath, ['config', 'init', configPath]);
    if (init.exitCode != 0) {
      throw StateError('veil config init failed: ${init.stderr}');
    }
    // A fresh config has no listener; add one so peers can dial us.
    await Process.run(veilCliPath, [
      '-c',
      configPath,
      'listen',
      'add',
      listenTransport,
    ]);
  }
  // Enable the separate app IPC socket (admin socket is admin-only).
  await Process.run(veilCliPath, [
    '-c',
    configPath,
    'config',
    'set',
    'ipc.enabled',
    'true',
  ]);
  await Process.run(veilCliPath, [
    '-c',
    configPath,
    'config',
    'set',
    'ipc.socket_uri',
    'unix://$socket',
  ]);
  return socket;
}

/// This node's shareable bootstrap invite (for the contact-add QR). Reads the
/// first listener + current identity from [configPath].
Future<BootstrapInvite> veilBootstrapInvite({
  required String veilCliPath,
  required String configPath,
}) async {
  final r = await Process.run(veilCliPath, [
    '-c',
    configPath,
    'bootstrap',
    'invite',
  ]);
  if (r.exitCode != 0) {
    throw StateError('veil bootstrap invite failed: ${r.stderr}');
  }
  final match = RegExp(r'veil:bootstrap\?\S+').firstMatch('${r.stdout}');
  if (match == null) {
    throw StateError('no invite URI in output: ${r.stdout}');
  }
  return BootstrapInvite.parse(match.group(0)!);
}

/// Redeem a scanned/pasted invite — appends the peer as a `[[bootstrap_peers]]`
/// entry so this node dials it (establishing the session in both directions).
Future<void> veilBootstrapJoin({
  required String veilCliPath,
  required String configPath,
  required String inviteUri,
}) async {
  final r = await Process.run(veilCliPath, [
    '-c',
    configPath,
    'bootstrap',
    'join',
    '--uri',
    inviteUri,
  ]);
  if (r.exitCode != 0) {
    throw StateError('veil bootstrap join failed: ${r.stderr}');
  }
}
