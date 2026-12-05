import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/async_read_scope.dart';

void main() {
  test(
    'round13: once a read missed its deadline it can decline further waits immediately',
    () async {
      final scope = AsyncReadScope(), raw = Completer<int>();
      var calls = 0;
      Future<int> action() {
        calls++;
        return raw.future;
      }

      await expectLater(
        scope.read(
          'contact',
          action,
          const Duration(milliseconds: 20),
          onClosed: () => -1,
          rejectIfTimedOut: true,
        ),
        throwsA(isA<TimeoutException>()),
      );
      await expectLater(
        scope
            .read(
              'contact',
              action,
              const Duration(seconds: 10),
              onClosed: () => -1,
              rejectIfTimedOut: true,
            )
            .timeout(const Duration(milliseconds: 50), onTimeout: () => -99),
        throwsA(isA<TimeoutException>()),
      );
      expect(calls, 1);
      raw.complete(1);
      await pumpEventQueue();
      expect(
        await scope.read(
          'contact',
          () async => 2,
          const Duration(seconds: 1),
          onClosed: () => -1,
          rejectIfTimedOut: true,
        ),
        2,
      );
      scope.close();
    },
  );

  test(
    'round13: attempt retirement releases caller but retains accepted read',
    () async {
      final scope = AsyncReadScope();
      final raw = Completer<bool>(), end = Completer<void>();
      var calls = 0;
      Future<bool> action() {
        calls++;
        return raw.future;
      }

      final first = scope.read<bool?>(
        'fetch',
        action,
        null,
        cancelWhen: end.future,
        onClosed: () => null,
      );
      end.complete();
      expect(await first, isNull);
      final secondEnd = Completer<void>();
      final second = scope.read<bool?>(
        'fetch',
        action,
        null,
        cancelWhen: secondEnd.future,
        onClosed: () => null,
      );
      expect(calls, 1);
      raw.complete(true);
      expect(await second, true);
      secondEnd.complete();
      scope.close();
    },
  );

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
