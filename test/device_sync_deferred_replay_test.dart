import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/domain/device_sync.dart';
import 'package:xveil/state/device_sync_deferred_replay.dart';

import 'support/clock_stand_cases.dart';

void main() {
  test('an inventory owner can track only its own deferred state kinds', () {
    fakeAsync((clock) {
      var reads = 0;
      final replay = DeviceSyncDeferredReplay(
        nowMs: () => 1000000,
        tracksKind: (kind) => kind == DeviceSyncKind.cloudEntry,
        reload: () async => reads++,
      );
      replay.noteTimestamp(DeviceSyncKind.settingSet, 1000000);
      clock.elapse(const Duration(minutes: 1));
      expect(reads, 0);
      replay.noteTimestamp(DeviceSyncKind.cloudEntry, 1000000);
      clock.elapse(const Duration(seconds: 30));
      expect(reads, 1);
      clock.elapse(const Duration(minutes: 1));
      expect(reads, 1);
      replay.close();
    });
  });

  final base = DateTime.utc(2026, 12, 9).millisecondsSinceEpoch;
  const interval = Duration(seconds: 30);

  test(
    'witness outage retries journal replay without waiting for wall time',
    () {
      fakeAsync((clock) {
        var reads = 0;
        final replay = DeviceSyncDeferredReplay(
          nowMs: () => base,
          reload: () async => reads++,
        );
        replay.noteTimestamp(DeviceSyncKind.settingSet, base + 3650 * 86400000);
        replay.requestReplay();
        replay.requestReplay();
        clock.elapse(interval);
        expect(reads, 1);
        clock.elapse(interval * 2);
        expect(reads, 1);
        replay.close();
      });
    },
  );

  DeviceSyncEvent setting(int stamp) => DeviceSyncEvent(
    kind: DeviceSyncKind.settingSet,
    key: 'theme',
    tsMs: stamp,
    payload: const {'v': 'dark'},
  );

  for (final seconds in clockStandOffsets) {
    test('clock stand: deferred journal reload after correction $seconds', () {
      fakeAsync((clock) {
        var wall = base;
        final event = setting(
          base + const Duration(minutes: 10).inMilliseconds,
        );
        var reads = 0;
        final applied = <DeviceSyncEvent>[];
        late DeviceSyncDeferredReplay replay;
        final gate = DeviceSyncApplyGate(
          nowMs: () => wall,
          onClockDeferred: (event) => replay.noteDeferred(event),
        );
        replay = DeviceSyncDeferredReplay(
          nowMs: () => wall,
          reload: () async {
            reads++;
            // Model a fresh read of the validated journal.
            if (deviceSyncEffectiveAt(event, wall)) {
              gate.offer(
                event,
                () =>
                    () async => applied.add(event),
              );
            } else {
              replay.noteDeferred(event);
            }
          },
        );
        expect(
          gate.offer(
            event,
            () =>
                () async => applied.add(event),
          ),
          isFalse,
        );
        clock.elapse(interval);
        expect(reads, 0);
        // Test the signed correction itself, not just a fixed shift from
        // an initially skewed wall clock.
        wall += seconds * 1000;
        final eligible = deviceSyncEffectiveAt(event, wall);
        clock.elapse(interval - const Duration(milliseconds: 1));
        expect(reads, 0);
        clock.elapse(const Duration(milliseconds: 1));
        expect(reads, eligible ? 1 : 0);
        expect(applied, eligible ? [event] : isEmpty);
        if (!eligible) {
          wall = event.tsMs;
          clock.elapse(interval);
        }
        expect(reads, 1);
        expect(applied, [event]);
        clock.elapse(const Duration(minutes: 2));
        expect(reads, 1, reason: 'no periodic full fold when idle');
        replay.close();
        gate.close();
        clock.flushMicrotasks();
      });
    });
  }

  test('failed reload is retried; overlapping notifications coalesce', () {
    fakeAsync((clock) {
      var reads = 0;
      final held = Completer<void>();
      final event = setting(base);
      final replay = DeviceSyncDeferredReplay(
        nowMs: () => base,
        reload: () async {
          reads++;
          if (reads == 1) throw StateError('temporary read failure');
          await held.future;
        },
      );
      replay.noteDeferred(event);
      clock.elapse(interval);
      expect(reads, 1);
      clock.elapse(interval);
      expect(reads, 2);
      for (var i = 0; i < 20; i++) {
        replay.noteDeferred(event);
      }
      clock.elapse(interval * 3);
      expect(reads, 2);
      held.complete();
      clock.flushMicrotasks();
      clock.elapse(interval);
      expect(reads, 3);
      replay.close();
      clock.elapse(interval * 3);
      expect(reads, 3);
    });
  });

  test('command and identity-document paths are not replayed as settings', () {
    fakeAsync((clock) {
      var reads = 0;
      final replay = DeviceSyncDeferredReplay(
        nowMs: () => base,
        reload: () async {
          reads++;
        },
      );
      for (final kind in [
        DeviceSyncKind.historyAsk,
        DeviceSyncKind.identityDoc,
        DeviceSyncKind.msgMirror,
        DeviceSyncKind.cloudCapability,
      ]) {
        replay.noteTimestamp(kind, base);
      }
      clock.elapse(interval * 3);
      expect(reads, 0);
      replay.close();
    });
  });

  test('close cancels deferred reload', () {
    fakeAsync((clock) {
      var reads = 0;
      final replay = DeviceSyncDeferredReplay(
        nowMs: () => base,
        reload: () async {
          reads++;
        },
      );
      replay.noteDeferred(setting(base));
      replay.close();
      clock.elapse(interval * 3);
      expect(reads, 0);
    });
  });
}
