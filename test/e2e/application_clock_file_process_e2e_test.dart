@Timeout(Duration(minutes: 15))
library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import '../support/clock_stand_cases.dart';
import 'device_process_fixture.dart';
import 'e2e_env.dart';
import 'multi_device_process_e2e_test.dart' as base;

void main() {
  final gate = E2eGate.read();

  test(
    'real file transfer in both directions across application clock corrections',
    () async {
      final fleet = await ProcessFleet.start(
        gate,
        labels: ['A', 'C'],
        adjustableApplicationClock: true,
      );
      addTearDown(fleet.dispose);
      final a = fleet.a, c = fleet.c;
      await base.introduceProcesses(a, c);
      final ai = (await base.deviceInfo(a))['identity'] as String;
      final ci = (await base.deviceInfo(c))['identity'] as String;
      var fileNumber = 0;
      final random = Random(20261209);

      Future<void> exchange(
        ProcessDevice sender,
        ProcessDevice receiver,
        String senderId,
        String receiverId, {
        required int offset,
      }) async {
        final name = 'clock-file-${++fileNumber}.bin';
        final bytes = Uint8List.fromList(
          List.generate(256 * 1024, (_) => random.nextInt(256)),
        );
        final source = File('${sender.dir.path}/source-$name');
        await source.writeAsBytes(bytes);
        final offer = await sender.checked(
          '/send_file',
          query: {'peer': receiverId, 'path': source.path, 'name': name},
        );
        final cid = offer['contentId'] as String;
        await waitUntil(
          () async => (await base.rows(
            receiver,
            senderId,
          )).any((row) => row['fileContentId'] == cid),
          what: '${sender.label} → ${receiver.label} file offer at ${offset}s',
        );
        expect(
          (await receiver.checked('/has_file', query: {'cid': cid}))['hasFile'],
          isFalse,
          reason: 'the receiver must retrieve the actual bytes',
        );
        final dest = File('${receiver.dir.path}/received-$name');
        final response = await receiver.call(
          '/download_file',
          query: {
            'peer': senderId,
            'cid': cid,
            'path': dest.path,
            'expect_size': '${bytes.length}',
            'timeout_ms': '60000',
          },
          timeout: const Duration(seconds: 75),
        );
        expect(
          response['ok'],
          isTrue,
          reason: '$name at ${offset}s: $response',
        );
        expect(await dest.readAsBytes(), orderedEquals(bytes));
        E2eLog.line(
          'APPLICATION_FILE_OFFSET_PASS seconds=$offset '
          'direction=${sender.label}-${receiver.label} bytes=${bytes.length}',
        );
      }

      await exchange(a, c, ai, ci, offset: 0);
      for (final seconds in clockStandOffsets) {
        await c.setApplicationClockOffset(Duration(seconds: seconds));
        await exchange(a, c, ai, ci, offset: seconds);
        await exchange(c, a, ci, ai, offset: seconds);
      }
    },
    skip: gate.skip,
  );
}
