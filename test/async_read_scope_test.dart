import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/async_read_scope.dart';

void main() {
  test(
    'deadline does not admit a duplicate read and close cancels waits',
    () async {
      final scope = AsyncReadScope();
      final raw = Completer<int>();
      var calls = 0;
      Future<int> read() {
        calls++;
        return raw.future;
      }

      await expectLater(
        scope.read(
          'file',
          read,
          const Duration(milliseconds: 20),
          onClosed: () => -1,
        ),
        throwsA(isA<TimeoutException>()),
      );
      final next = scope.read(
        'file',
        read,
        const Duration(seconds: 1),
        onClosed: () => -1,
      );
      expect(calls, 1);
      scope.close();
      expect(await next, -1);
      expect(raw.isCompleted, false);
      raw.complete(7);
      await pumpEventQueue();
      expect(
        await scope.read('file', read, Duration.zero, onClosed: () => -1),
        -1,
      );
      expect(calls, 1);
    },
  );
}
