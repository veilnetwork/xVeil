import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/flutter_worker_start.dart';

void main() {
  test(
    'the existing process lock is held for the whole worker callback',
    serializedFlutterWorker(() async {
      final result = await Process.run('python3', [
        '-c',
        r"""
import fcntl
with open('.dart_tool/xveil-worker-start.lock', 'a') as lock:
    try:
        fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        pass
    else:
        raise SystemExit('another worker could acquire the startup lock')
""",
      ]);
      expect(result.exitCode, 0, reason: result.stderr.toString());
    }),
    skip: !(Platform.isMacOS || Platform.isLinux),
  );

  test(
    'concurrent starts queue and a failed worker releases the next',
    () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      final events = <int>[];
      final first = serializedFlutterWorker(() async {
        entered.complete();
        await release.future;
        events.add(1);
        throw StateError('failed start');
      })();
      final failed = expectLater(first, throwsStateError);
      await entered.future;
      final second = serializedFlutterWorker(() async => events.add(2))();
      final third = serializedFlutterWorker(() async => events.add(3))();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      release.complete();
      await Future.wait([failed, second, third]);
      expect(events, [1, 2, 3]);
    },
  );
}
