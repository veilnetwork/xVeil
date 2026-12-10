import 'dart:convert';
import 'dart:io';

import 'package:xveil/data/local_process_liveness.dart';

/// Standalone desktop qualification of the production read-only liveness
/// reader. The only child is this executable; no unrelated process is stopped.
Future<void> main(List<String> args) async {
  if (args.length == 1 && args.single == 'child') {
    stdout.writeln('ready');
    await stdout.flush();
    await stdin.first;
    return;
  }
  if (args.isNotEmpty) throw ArgumentError('run without arguments');
  if (localProcessAlive(pid) != true || localProcessAlive(0) != null) {
    throw StateError('current/invalid process classification failed');
  }
  final child = await Process.start(Platform.resolvedExecutable, ['child']);
  var exited = false;
  try {
    final ready = await child.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first
        .timeout(const Duration(seconds: 10));
    if (ready != 'ready' || localProcessAlive(child.pid) != true) {
      throw StateError('running child classification failed');
    }
    child.stdin.writeln('done');
    await child.stdin.close();
    final code = await child.exitCode.timeout(const Duration(seconds: 10));
    exited = true;
    if (code != 0 || localProcessAlive(child.pid) != false) {
      throw StateError('exited child classification failed');
    }
    stdout.writeln('XVEIL_PROCESS_LIVENESS_PASS current/running/exited/invalid');
  } finally {
    if (!exited) {
      child.kill();
      await child.exitCode;
    }
  }
}
