@Timeout(Duration(minutes: 12))
library;

import 'package:flutter_test/flutter_test.dart';

import '../support/clock_stand_cases.dart';
import 'device_process_fixture.dart';
import 'e2e_env.dart';
import 'multi_device_process_e2e_test.dart' as base;

void main() {
  final gate = E2eGate.read();
  test(
    'linked chat history and edits converge while the sibling clock differs',
    () async {
      final fleet = await ProcessFleet.start(
        gate,
        adjustableApplicationClock: true,
      );
      addTearDown(fleet.dispose);
      final a = fleet.a, b = fleet.b, c = fleet.c;
      await base.introduceProcesses(a, c);
      await base.linkProcesses(a, b);
      final ai = (await base.deviceInfo(a))['identity'] as String;
      final ci = (await base.deviceInfo(c))['identity'] as String;
      await waitUntil(
        () async => await base.contactStatus(b, ci) == 'accepted',
        what: 'B has the accepted contact through the linked identity',
      );

      final expected = <String, String>{};
      final participants = [(a, ci), (b, ci), (c, ai)];

      Future<Map<String, dynamic>> uniqueBody(
        ProcessDevice device,
        String peer,
        String body,
      ) async {
        final matches = (await base.rows(
          device,
          peer,
        )).where((row) => row['body'] == body).toList();
        expect(matches, hasLength(1));
        return matches.single;
      }

      Future<String> exchange(
        ProcessDevice sender,
        String peer,
        String body,
      ) async {
        await sender.checked(
          '/send_message',
          query: {'peer': peer, 'text': body},
        );
        await waitUntil(
          () async {
            for (final (device, conversation) in participants) {
              final rows = await base.rows(device, conversation);
              if (rows.where((m) => m['body'] == body).length != 1) {
                return false;
              }
            }
            return true;
          },
          what: 'A, B and C all hold exactly one copy of $body',
          timeout: const Duration(seconds: 45),
        );
        final id = (await uniqueBody(a, ci, body))['id'] as String;
        for (final (device, conversation) in participants) {
          expect((await uniqueBody(device, conversation, body))['id'], id);
        }
        expected[id] = body;
        return id;
      }

      Future<void> edit(String id, String body) async {
        await a.checked('/edit_message', query: {'id': id, 'text': body});
        await waitUntil(
          () async {
            for (final (device, conversation) in participants) {
              final matches = (await base.rows(
                device,
                conversation,
              )).where((m) => m['id'] == id).toList();
              if (matches.length != 1 || matches.single['body'] != body) {
                return false;
              }
            }
            return true;
          },
          what: 'all three devices apply the same edit for $id',
          timeout: const Duration(seconds: 45),
        );
        expected[id] = body;
      }

      final reference = await exchange(a, ci, 'linked-clock-reference');
      await edit(reference, 'linked-clock-reference-edited');
      for (final seconds in clockStandOffsets) {
        await b.setApplicationClockOffset(Duration(seconds: seconds));
        final outgoing = await exchange(a, ci, 'linked-clock-out-$seconds');
        await exchange(c, ai, 'linked-clock-in-$seconds');
        await edit(outgoing, 'linked-clock-edit-$seconds');
        E2eLog.line('APPLICATION_DEVICE_HISTORY_OFFSET_PASS seconds=$seconds');
      }

      await b.setApplicationClockOffset(Duration.zero);
      await b.restart();
      await waitUntil(
        () async {
          final rows = await base.rows(b, ci);
          return expected.entries.every(
            (entry) =>
                rows
                    .where(
                      (m) => m['id'] == entry.key && m['body'] == entry.value,
                    )
                    .length ==
                1,
          );
        },
        what:
            'B retains every message and edit after restart with correct time',
        timeout: const Duration(seconds: 60),
      );
      final rows = await base.rows(b, ci);
      for (final id in expected.keys) {
        expect(rows.where((row) => row['id'] == id), hasLength(1));
      }
      E2eLog.line(
        'APPLICATION_DEVICE_HISTORY_COLD_PASS count=${expected.length}',
      );
    },
    skip: gate.skip,
  );
}
