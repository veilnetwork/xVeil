@Timeout(Duration(minutes: 15))
library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';

import 'device_process_fixture.dart';
import 'e2e_env.dart';
import 'multi_device_process_e2e_test.dart' as base;

void main() {
  final gate = E2eGate.read();
  test(
    'actual file writes continue after sender and receiver clock corrections',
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
      final random = Random(20261210);
      const size = 64 * 1024 * 1024;

      Future<void> transfer(
        ProcessDevice sender,
        ProcessDevice receiver,
        String senderId,
        String receiverId,
        Duration correction,
      ) async {
        final name = 'clock-during-download-${sender.label}.bin';
        final source = File('${sender.dir.path}/source-$name');
        final output = source.openWrite();
        try {
          const blockSize = 256 * 1024;
          for (var i = 0; i < size; i += blockSize) {
            output.add(
              Uint8List.fromList(
                List.generate(blockSize, (_) => random.nextInt(256)),
              ),
            );
            // Bound the generation queue and allow I/O to complete.
            await output.flush();
          }
        } finally {
          await output.close();
        }
        final originalHash = await sha256.bind(source.openRead()).first;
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
          what: 'large file offer $name is visible',
        );
        expect(
          (await receiver.checked('/has_file', query: {'cid': cid}))['hasFile'],
          isFalse,
        );

        final dest = File('${receiver.dir.path}/received-$name');
        var finished = false;
        Future<int> extent() async =>
            await dest.exists() ? await dest.length() : 0;
        Future<Map<String, dynamic>> download() async {
          try {
            return await receiver.call(
              '/download_file',
              query: {
                'peer': senderId,
                'cid': cid,
                'path': dest.path,
                'expect_size': '$size',
                'timeout_ms': '300000',
              },
              timeout: const Duration(minutes: 6),
            );
          } finally {
            finished = true;
          }
        }

        Future<void> changeClockInFlight() async {
          await waitUntil(
            () async {
              final bytes = await extent();
              return bytes > 0 || finished;
            },
            what: 'verified writes begin for $name',
            timeout: const Duration(seconds: 90),
            interval: const Duration(milliseconds: 30),
          );
          final before = await extent();
          expect(before, inExclusiveRange(0, size));
          expect(finished, isFalse, reason: 'transfer must still be active');
          await c.setApplicationClockOffset(correction);
          final after = await extent();
          expect(finished, isFalse, reason: 'correction must occur in flight');
          expect(after, lessThan(size), reason: 'writes must still be pending');
          E2eLog.line(
            'APPLICATION_FILE_INFLIGHT_CORRECTION '
            'direction=${sender.label}-${receiver.label} '
            'seconds=${correction.inSeconds} extentBefore=$before '
            'extentAfter=$after total=$size',
          );
        }

        try {
          final results = await Future.wait<Object?>([
            download(),
            changeClockInFlight(),
          ], eagerError: true);
          final reply = results.first as Map;
          expect(reply['ok'], isTrue, reason: '$name: $reply');
          expect(await dest.length(), size);
          expect(await sha256.bind(dest.openRead()).first, originalHash);
          E2eLog.line(
            'APPLICATION_FILE_INFLIGHT_PASS direction='
            '${sender.label}-${receiver.label} bytes=$size',
          );
        } finally {
          if (!finished) {
            await receiver.checked('/download_cancel', query: {'cid': cid});
          }
        }
      }

      // C is the receiver for the forward jump, then the sender for the
      // backward jump. Both corrections happen after real destination writes.
      await transfer(a, c, ai, ci, const Duration(days: 3650));
      await transfer(c, a, ci, ai, const Duration(days: -3650));
    },
    skip: gate.skip,
  );
}
