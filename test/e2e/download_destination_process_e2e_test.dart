@Timeout(Duration(minutes: 5))
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'device_process_fixture.dart';
import 'e2e_env.dart';
import 'multi_device_process_e2e_test.dart' as base;

void main() {
  final gate = E2eGate.read();
  test(
    'diagnostic downloads reserve their destination without replacing a file',
    () async {
      final fleet = await ProcessFleet.start(gate, labels: ['A', 'C']);
      addTearDown(fleet.dispose);
      final a = fleet.a, c = fleet.c;
      await base.introduceProcesses(a, c);
      final ai = (await base.deviceInfo(a))['identity'] as String;
      final ci = (await base.deviceInfo(c))['identity'] as String;
      final source = File('${c.dir.path}/download-source.bin');
      final bytes = Uint8List.fromList(List.generate(32768, (i) => i & 255));
      await source.writeAsBytes(bytes);
      final sent = await c.checked(
        '/send_file',
        query: {
          'peer': ai,
          'path': source.path,
          'name': 'download-on-demand.sh',
        },
      );
      final cid = sent['contentId'] as String;
      await waitUntil(
        () async =>
            (await base.rows(a, ci)).any((row) => row['fileContentId'] == cid),
        what: 'the receiver knows the file offer',
      );
      final before = await a.checked('/has_file', query: {'cid': cid});
      expect(before['hasFile'], isFalse, reason: 'test a requested transfer');

      Future<Map<String, dynamic>> download(
        File dest,
        int expectedSize, {
        bool multiple = false,
      }) => a.call(
        '/download_file',
        query: {
          'peer': ci,
          if (multiple) 'peers': ai,
          'cid': cid,
          'path': dest.path,
          'expect_size': '$expectedSize',
          'timeout_ms': '30000',
        },
        timeout: const Duration(seconds: 45),
      );
      final occupied = File('${a.dir.path}/existing.bin');
      const original = 'pre-existing output';
      await occupied.writeAsString(original);
      final collision = await download(occupied, bytes.length + 1);
      expect(collision['ok'], isFalse);
      expect(await occupied.exists(), isTrue);
      expect(await occupied.readAsString(), original);
      expect(collision['error'], 'destination already exists');

      final fresh = File('${a.dir.path}/fresh.bin');
      final saved = await download(fresh, bytes.length, multiple: true);
      expect(saved['ok'], isTrue, reason: 'a free destination is usable');
      expect(await fresh.readAsBytes(), bytes);

      final checkedSize = File('${a.dir.path}/checked-size.bin');
      final mismatch = await download(checkedSize, bytes.length + 1);
      expect(mismatch['ok'], isFalse);
      expect(mismatch['error'], 'destination size mismatch');
      expect(await checkedSize.readAsBytes(), bytes);

      final shared = File('${a.dir.path}/shared.bin');
      final replies = await Future.wait([
        download(shared, bytes.length),
        download(shared, bytes.length),
      ]);
      expect(replies.where((reply) => reply['ok'] == true), hasLength(1));
      expect(
        replies.where(
          (reply) => reply['error'] == 'destination already exists',
        ),
        hasLength(1),
      );
      expect(await shared.readAsBytes(), bytes);

      final encrypted = await a.call(
        '/download_file',
        query: {'peer': ci, 'cid': cid, 'timeout_ms': '30000'},
        timeout: const Duration(seconds: 45),
      );
      expect(encrypted['ok'], isTrue);
      expect(
        (await a.checked('/has_file', query: {'cid': cid}))['hasFile'],
        isTrue,
      );
    },
    skip: gate.skip,
  );
}
