@Timeout(Duration(minutes: 8))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/domain/device_sync.dart';
import 'package:xveil/state/device_settings_sync.dart';

import 'device_process_fixture.dart';
import 'e2e_env.dart';
import 'multi_device_process_e2e_test.dart' as base;

void main() {
  final gate = E2eGate.read();

  test(
    'linked preference converges inside clock tolerance and after correction',
    () async {
      final fleet = await ProcessFleet.start(
        gate,
        labels: ['A', 'B'],
        adjustableApplicationClock: true,
      );
      addTearDown(fleet.dispose);
      final a = fleet.a, b = fleet.b;
      final group = await base.linkProcesses(a, b);
      const key = kSyncShowReactions;
      const slot = 'settingSet|$key';

      Future<bool?> persisted(ProcessDevice d) async =>
          (await d.checked('/prefs'))[key] as bool?;

      Future<int?> effectiveTimestamp(ProcessDevice d, bool value) async {
        final row =
            ((await d.checked('/device_events'))['events'] as Map)[slot];
        if (row is Map &&
            (row['payload'] as Map?)?['v'] == (value ? '1' : '0')) {
          return row['ts'] as int?;
        }
        return null;
      }

      Future<void> publish(bool value) async {
        await a.checked(
          '/pref_set',
          query: {'key': key, 'v': value ? '1' : '0'},
        );
        await waitUntil(
          () async =>
              await persisted(a) == value &&
              (await effectiveTimestamp(a, value)) != null,
          what: 'A has durably published the normal preference',
        );
      }

      Future<void> applied(bool value) => waitUntil(
        () async => await persisted(b) == value,
        what: 'B applies the normal mirrored preference ($value)',
        timeout: const Duration(seconds: 90),
      );

      await publish(false);
      await applied(false);

      await b.setApplicationClockOffset(const Duration(minutes: -2));
      await publish(true);
      await applied(true);
      E2eLog.line('APPLICATION_DEVICE_PREF_WITHIN_TOLERANCE_PASS');

      // The reader now has a badly incorrect calendar. A is unchanged: it
      // publishes an ordinary preference through its normal controller.
      await b.setApplicationClockOffset(const Duration(days: -3650));
      await publish(false);
      final ts = (await effectiveTimestamp(a, false))!;
      await waitUntil(
        () async {
          final bodies =
              (await b.checked(
                    '/group_state',
                    query: {'group': group},
                  ))['bodies']
                  as List;
          return bodies
              .whereType<String>()
              .map(DeviceSyncEvent.fromBody)
              .any(
                (event) =>
                    event != null &&
                    event.kind == DeviceSyncKind.settingSet &&
                    event.key == key &&
                    event.tsMs == ts &&
                    event.payload['v'] == '0',
              );
        },
        what: 'B has the ordinary signed preference in its group journal',
        timeout: const Duration(seconds: 90),
      );
      expect(
        await persisted(b),
        isTrue,
        reason: 'the existing calendar eligibility policy remains in force',
      );
      E2eLog.line('APPLICATION_DEVICE_PREF_DURABLE_WHILE_DEFERRED');

      await b.setApplicationClockOffset(Duration.zero);
      // No explicit resync, re-publication or restart. The bridge's deferred
      // replay must re-read the already durable journal and apply the value.
      await applied(false);
      expect(await effectiveTimestamp(b, false), ts);
      E2eLog.line('APPLICATION_DEVICE_PREF_CORRECTION_RECOVERY_PASS');
    },
    skip: gate.skip,
  );
}
