import 'dart:async';
import 'dart:io';

// Nested flutter tests in one checkout rebuild the same native asset manifest
// and signed dylibs. POSIX file locks are process-wide, so queue local callers
// too. Release after startup for long-lived workers, after exit for crash probes.
Future<void> _tail = Future.value();

Future<void> Function() serializedFlutterWorker(Future<void> Function() run) {
  return () async {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    try {
      await previous;
      final lock = await File(
        '.dart_tool/xveil-worker-start.lock',
      ).open(mode: FileMode.append);
      try {
        await lock.lock(FileLock.blockingExclusive);
        await run();
      } finally {
        await lock.close();
      }
    } finally {
      done.complete();
    }
  };
}
