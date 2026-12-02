import 'dart:convert';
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
  if (File(runtime).existsSync() &&
      (assets.existsSync() || Platform.isMacOS && assets.parent.existsSync())) {
    final temporary = await Directory.systemTemp.createTemp(
      'xveil-dart-probe-',
    );
    addTearDown(() => temporary.delete(recursive: true));
    final kernel = '${temporary.path}/probe.dill';
    final probeAssets = Platform.isMacOS
        ? await _snapshotMacAssets(assets, temporary)
        : assets.absolute.path;
    final compile = await Process.run(runtime, [
      compiler,
      '--platform=$sdk/lib/_internal/vm_platform_strong.dill',
      '--packages=${File('.dart_tool/package_config.json').absolute.path}',
      '--native-assets=$probeAssets',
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

Future<String> _snapshotMacAssets(File assets, Directory temporary) async {
  final localManifest = File('${temporary.path}/native_assets.json');
  final elapsed = Stopwatch()..start();
  while (true) {
    try {
      final manifest =
          jsonDecode(await assets.readAsString()) as Map<String, dynamic>;
      final targets = manifest['native-assets'] as Map<String, dynamic>;
      final copies = <String, String>{};
      for (final target in targets.values.cast<Map<String, dynamic>>()) {
        for (final mapping in target.values.cast<List<dynamic>>()) {
          if (mapping case ['absolute', final String original]) {
            final source = File(original);
            mapping[1] = copies[original] ??= (await source.copy(
              '${temporary.path}/${copies.length}-${source.uri.pathSegments.last}',
            )).path;
          }
        }
      }
      if (copies.isNotEmpty) {
        // Flutter replaces and signs its shared test libraries in place.
        // Verify the copies so a probe also survives a rebuild during copying.
        final verified = await Process.run('/usr/bin/codesign', [
          '--verify',
          '--strict',
          ...copies.values,
        ]);
        if (verified.exitCode != 0) {
          throw FileSystemException(
            'Could not verify the probe libraries: ${verified.stderr}',
            assets.path,
          );
        }
      }
      await localManifest.writeAsString(jsonEncode(manifest));
      return localManifest.path;
    } catch (error) {
      if ((error is! FileSystemException && error is! FormatException) ||
          elapsed.elapsed >= const Duration(seconds: 10)) {
        rethrow;
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
}
