// Stand-only entry point. No user profile, no recovery material, no network.
// The host supplies a newly generated handle and starts a fresh process for
// every step. The fixed bytes are a synthetic wrapping key.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xveil/data/storage/trusted_renewal_vault.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    const MaterialApp(
      home: Scaffold(body: Center(child: Text('Synthetic keychain probe'))),
    ),
  );
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(_probe());
  });
}

const _androidProbe = MethodChannel('xveil/synthetic_vault_probe');

Future<void> _probe() async {
  String? mode = Platform.environment['XVEIL_VAULT_PROBE_MODE'];
  String? handle = Platform.environment['XVEIL_VAULT_PROBE_HANDLE'];
  if (Platform.isAndroid) {
    final args = await _androidProbe.invokeMapMethod<String, String>(
      'arguments',
    );
    mode = args?['mode'];
    handle = args?['handle'];
  }
  if (handle == null || !RegExp(r'^[a-f0-9]{32}$').hasMatch(handle)) {
    await _report('XVEIL_VAULT_PROBE:invalid-handle', false);
    return;
  }
  const vault = TrustedRenewalVault();
  final fixture = base64Encode(List<int>.generate(32, (i) => i));
  try {
    switch (mode) {
      case 'enroll':
        if (await vault.read(handle) != null) {
          throw StateError('fixture handle already occupied');
        }
        await vault.write(handle, fixture);
        if (await vault.read(handle) != fixture) {
          throw StateError('key did not round-trip');
        }
      case 'verify':
        if (await vault.read(handle) != fixture) {
          throw StateError('key did not survive process restart');
        }
      case 'forget':
        await vault.delete(handle);
        if (await vault.read(handle) != null) {
          throw StateError('key still present after deletion');
        }
      case 'absent':
        if (await vault.read(handle) != null) {
          throw StateError('key returned after deletion and restart');
        }
      default:
        throw StateError('unknown probe mode');
    }
    await _report('XVEIL_VAULT_PROBE:$handle:$mode:ok', true);
  } catch (error) {
    final code = error is PlatformException ? ':${error.code}' : '';
    await _report(
      'XVEIL_VAULT_PROBE:$handle:$mode:failed:${error.runtimeType}$code',
      false,
    );
  }
}

Future<void> _report(String message, bool ok) async {
  if (Platform.isAndroid) {
    await _androidProbe.invokeMethod<void>('complete', message);
    return;
  }
  if (Platform.isWindows) {
    final path = Platform.environment['XVEIL_VAULT_PROBE_RESULT'];
    if (path == null || !RegExp(r'^[YZ]:[\\/]').hasMatch(path)) {
      exit(2);
    }
    await File(path).writeAsString('$message\n', flush: true);
    exit(ok ? 0 : 1);
  }
  final output = ok ? stdout : stderr;
  output.writeln(message);
  await output.flush();
  exit(ok ? 0 : 1);
}
