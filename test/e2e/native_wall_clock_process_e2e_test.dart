@Timeout(Duration(minutes: 8))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import '../support/clock_stand_cases.dart';
import 'device_process_fixture.dart';
import 'e2e_env.dart';
import 'multi_device_process_e2e_test.dart' as base;

Future<ProcessFleet> _startSkewedFleet(
  E2eGate gate,
  String witnesses,
  Map<String, Duration> offsets,
) async {
  final work = await e2eTempRoot('xveil-clock-interpose-');
  addTearDown(() => work.delete(recursive: true));
  final library = '${work.path}/native_clock.dylib';
  final cc = await Process.run('clang', [
    '-dynamiclib',
    '-Wall',
    '-Wextra',
    '-Werror',
    'test/e2e/support/native_clock_darwin.c',
    '-o',
    library,
  ]);
  expect(cc.exitCode, 0, reason: '${cc.stderr}');
  final startedUnix = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final fleet = await ProcessFleet.start(
    gate,
    labels: offsets.keys.toList(),
    nativeWallClocks: {
      for (final entry in offsets.entries)
        entry.key: (
          library: library,
          witnessDefines: witnesses,
          offset: entry.value,
        ),
    },
  );
  addTearDown(fleet.dispose);
  for (final device in fleet.devices.values) {
    final proof =
        jsonDecode(
              await File(
                '${device.dir.path}/native-wall-proof.json',
              ).readAsString(),
            )
            as Map<String, dynamic>;
    final localUnix = proof['wallUnix'] as int;
    final verifiedLowerBound = proof['earliestUnix'] as int;
    final verifiedUpperBound = proof['latestUnix'] as int;
    final offset = offsets[device.label]!.inSeconds;
    final nowUnix = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    expect(localUnix - offset, inInclusiveRange(startedUnix, nowUnix));
    expect(proof['veilWallObserved'], isTrue);
    expect(verifiedLowerBound, inInclusiveRange(startedUnix - 12, nowUnix));
    expect(
      verifiedUpperBound,
      inInclusiveRange(verifiedLowerBound, nowUnix + 12),
    );
    E2eLog.line(
      '${device.label} verified a live witness interval at native offset ${offset}s',
    );
  }

  return fleet;
}

/// Two embedded Veil instances see different libc calendar values from boot.
/// The relay island, witness services and monotonic clocks run at normal time.
void main() {
  final gate = E2eGate.read();
  final witnesses = Platform.environment['XVEIL_E2E_WITNESS_DEFINES'];
  final skip =
      !Platform.isMacOS || witnesses == null || !File(witnesses).existsSync()
      ? 'requires macOS and XVEIL_E2E_WITNESS_DEFINES pointing to three test witness pins'
      : gate.skip;
  for (final seconds in clockStandMagnitudes) {
    test(
      'nodes cold boot at opposite native calendar offsets with pinned witnesses ($seconds s)',
      () async {
        final magnitude = Duration(seconds: seconds);
        final fleet = await _startSkewedFleet(gate, witnesses!, {
          'A': -magnitude,
          'C': magnitude,
        });
        final a = fleet.a, c = fleet.c;
        await base.introduceProcesses(a, c);
        final ai = (await base.deviceInfo(a))['identity'] as String;
        final ci = (await base.deviceInfo(c))['identity'] as String;
        expect(ai, isNot(ci));

        Future<void> checkText(
          ProcessDevice sender,
          ProcessDevice receiver,
          String senderId,
          String receiverId,
        ) async {
          final text = 'native-skew-${sender.label}-${receiver.label}';
          await sender.checked(
            '/send_message',
            query: {'peer': receiverId, 'text': text},
          );
          await base.hasBody(receiver, senderId, text);
          await waitUntil(
            () async => (await base.rows(sender, receiverId)).any(
              (row) => row['body'] == text && row['status'] == 'delivered',
            ),
            what: '${sender.label} receives the delivery receipt',
          );
        }

        await checkText(a, c, ai, ci);
        await checkText(c, a, ci, ai);
        E2eLog.line('NATIVE_CLOCK_BIDIRECTIONAL_TEXT_PASS');

        Future<Map?> call(ProcessDevice device) async =>
            (await device.checked('/call_state'))['call'] as Map?;
        for (final (caller, receiver, peer, media) in [
          (a, c, ci, 'audio'),
          (c, a, ai, 'video'),
        ]) {
          final response = await caller.checked(
            '/call_place',
            query: {'peer': peer, 'media': media},
          );
          final id = (response['call'] as Map)['callId'];
          await waitUntil(() async {
            final current = await call(receiver);
            return current?['callId'] == id && current?['status'] == 'ringing';
          }, what: '$media call reaches ${receiver.label}');
          await caller.checked('/call_hangup');
          await waitUntil(
            () async => (await call(receiver))?['status'] != 'ringing',
            what: '$media call closes remotely',
          );
        }
        E2eLog.line('NATIVE_CLOCK_BIDIRECTIONAL_CALL_SIGNAL_PASS');

        final source = File('${a.dir.path}/native-clock-file.bin');
        final random = Random(31);
        final bytes = Uint8List.fromList(
          List.generate(256 * 1024, (_) => random.nextInt(256)),
        );
        await source.writeAsBytes(bytes);
        final offer = await a.checked(
          '/send_file',
          query: {
            'peer': ci,
            'path': source.path,
            'name': 'native-clock-file.bin',
          },
        );
        final cid = offer['contentId'] as String;
        await waitUntil(
          () async => (await base.rows(
            c,
            ai,
          )).any((row) => row['fileContentId'] == cid),
          what: 'the skewed receiver sees the file offer',
        );
        final destination = File('${c.dir.path}/received.bin');
        final download = await c.call(
          '/download_file',
          timeout: const Duration(seconds: 70),
          query: {
            'peer': ai,
            'cid': cid,
            'path': destination.path,
            'expect_size': '${bytes.length}',
            'timeout_ms': '60000',
          },
        );
        expect(download['ok'], isTrue, reason: '$download');
        expect(await destination.readAsBytes(), orderedEquals(bytes));
        E2eLog.line('NATIVE_CLOCK_FILE_CHECKSUM_PASS');
      },
      skip: skip,
    );
  }

  for (final seconds in clockStandMagnitudes) {
    test(
      'linked devices synchronize under opposite native calendar offsets ($seconds s)',
      () async {
        final magnitude = Duration(seconds: seconds);
        final fleet = await _startSkewedFleet(gate, witnesses!, {
          'A': magnitude,
          'B': -magnitude,
          'C': const Duration(hours: 1),
        });
        final a = fleet.a, b = fleet.b, c = fleet.c;
        await base.introduceProcesses(a, c);
        final ai = (await base.deviceInfo(a))['identity'] as String;
        final ci = (await base.deviceInfo(c))['identity'] as String;
        await a.checked(
          '/send_message',
          query: {'peer': ci, 'text': 'older-device-history'},
        );
        await base.hasBody(c, ai, 'older-device-history');

        await base.linkProcesses(a, b);
        await base.hasBody(b, ci, 'older-device-history');
        await c.checked(
          '/send_message',
          query: {'peer': ai, 'text': 'both-devices-incoming'},
        );
        await base.hasBody(a, ci, 'both-devices-incoming');
        await base.hasBody(b, ci, 'both-devices-incoming');
        await b.checked(
          '/send_message',
          query: {'peer': ci, 'text': 'slow-device-outgoing'},
        );
        await base.hasBody(c, ai, 'slow-device-outgoing');
        await base.hasBody(a, ci, 'slow-device-outgoing');

        await b.stop();
        await a.checked(
          '/send_message',
          query: {'peer': ci, 'text': 'fast-device-while-sibling-away'},
        );
        await base.hasBody(c, ai, 'fast-device-while-sibling-away');
        await c.stop();
        await b.start();
        await base.hasBody(b, ci, 'fast-device-while-sibling-away');
        E2eLog.line('NATIVE_CLOCK_LINKED_HISTORY_AND_RESTART_PASS');
      },
      skip: skip,
    );
  }
}
