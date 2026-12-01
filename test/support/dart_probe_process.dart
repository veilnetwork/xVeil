import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Start a standalone test probe without running Dart's native build hooks
/// again. Parallel `dart run` processes otherwise rewrite the same native
/// libraries under `.dart_tool/lib` while their peers are opening them.
Future<Process> startDartProbe(
  String script,
  List<String> arguments, {
  bool processGroup = false,
}) async {
  final environment = {
    'TMPDIR': Platform.isMacOS ? '/private/tmp/' : Directory.systemTemp.path,
  };
  final assets = File(
    'build/native_assets/${Platform.operatingSystem}/native_assets.json',
  );
  // The compiler, platform kernel and runner must come from the same SDK.
  final flutterCache = File(
    Platform.resolvedExecutable,
  ).parent.parent.parent.parent;
  final sdk = '${flutterCache.path}/dart-sdk';
  final runtime = '$sdk/bin/dartaotruntime';
  final compiler = '$sdk/bin/snapshots/gen_kernel_aot.dart.snapshot';
  final List<String> command;
  if (assets.existsSync() && File(runtime).existsSync()) {
    final temporary = await Directory.systemTemp.createTemp(
      'xveil-dart-probe-',
    );
    addTearDown(() => temporary.delete(recursive: true));
    final kernel = '${temporary.path}/probe.dill';
    final compile = await Process.run(runtime, [
      compiler,
      '--platform=$sdk/lib/_internal/vm_platform_strong.dill',
      '--packages=${File('.dart_tool/package_config.json').absolute.path}',
      '--native-assets=${assets.absolute.path}',
      '--output=$kernel',
      script,
    ], environment: environment);
    if (compile.exitCode != 0) {
      throw StateError(
        'Cannot compile $script: ${compile.stdout}${compile.stderr}',
      );
    }
    command = ['$sdk/bin/dart', '--disable-dart-dev', kernel, ...arguments];
  } else {
    command = ['dart', 'run', script, ...arguments];
  }
  if (processGroup) {
    return Process.start('python3', [
      '-c',
      'import os,sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])',
      ...command,
    ], environment: environment);
  }
  return Process.start(
    command.first,
    command.sublist(1),
    environment: environment,
  );
}
