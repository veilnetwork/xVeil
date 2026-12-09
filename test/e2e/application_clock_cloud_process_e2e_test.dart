@Timeout(Duration(minutes: 10))
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/domain/content_manifest.dart';
import 'package:xveil/domain/device_sync.dart';

import 'device_process_fixture.dart';
import 'e2e_env.dart';
import 'multi_device_process_e2e_test.dart' as base;

void main() {
  final gate = E2eGate.read();

  test(
    'cloud inventory recovers after clock correction and preserves file bytes',
    () async {
      final fleet = await ProcessFleet.start(
        gate,
        labels: ['A', 'B'],
        adjustableApplicationClock: true,
      );
      addTearDown(fleet.dispose);
      final a = fleet.a, b = fleet.b;
      final group = await base.linkProcesses(a, b);
      await a.checked('/cloud_state');
      await b.checked('/cloud_state');

      Future<Map?> item(ProcessDevice device, String id) async {
        final rows = (await device.checked('/cloud_state'))['items'] as List;
        return rows
            .whereType<Map>()
            .where((row) => row['id'] == id)
            .firstOrNull;
      }

      Future<Map?> folder(ProcessDevice device, String id) async {
        final rows = (await device.checked('/cloud_state'))['folders'] as List;
        return rows
            .whereType<Map>()
            .where((row) => row['id'] == id)
            .firstOrNull;
      }

      Future<String> put(int seed) async {
        const size = 32768;
        final name = 'clock-cloud-$seed.bin';
        final bytes = Uint8List.fromList([
          for (var i = 0; i < size; i++) (seed + i * 31) & 255,
        ]);
        final result = await a.checked(
          '/cloud_put',
          query: {'name': name, 'size': '$size', 'seed': '$seed'},
        );
        expect(result['cid'], ContentManifest.fromBytes(name, bytes).contentId);
        expect(result['size'], size);
        return result['id'] as String;
      }

      Future<void> verifyFile(String id) async {
        await waitUntil(
          () async => await item(b, id) != null,
          what: 'B sees the cloud file metadata',
          timeout: const Duration(seconds: 90),
        );
        expect((await item(b, id))!['cid'], (await item(a, id))!['cid']);
        expect((await item(b, id))!['local'], isFalse);
        final fetched = await b.checked('/cloud_fetch', query: {'id': id});
        expect(fetched['local'], isTrue);
        final verified = (await b.checked('/cloud_verify'))['verified'] as Map;
        expect(verified[id], isTrue);
      }

      await b.setApplicationClockOffset(const Duration(minutes: -2));
      final first = await put(81);
      await verifyFile(first);
      E2eLog.line('APPLICATION_CLOUD_WITHIN_TOLERANCE_PASS');

      await b.setApplicationClockOffset(const Duration(days: -3650));
      final deferred = await put(82);
      // Establish that the actual validated journal already has the file row,
      // rather than testing a network delivery delayed until correction.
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
                    event.kind == DeviceSyncKind.cloudEntry &&
                    event.key == deferred &&
                    event.payload['del'] != true,
              );
        },
        what: 'B has the deferred file in its durable group journal',
        timeout: const Duration(seconds: 90),
      );
      expect(
        await item(b, deferred),
        isNull,
        reason: 'the existing signed-state eligibility rule still applies',
      );
      await b.setApplicationClockOffset(Duration.zero);
      // No resync, re-publish, or process restart.
      await verifyFile(deferred);
      E2eLog.line('APPLICATION_CLOUD_DEFERRED_RECOVERY_PASS');

      // Ordinary metadata edits arriving at a reader whose clock is far ahead.
      await b.setApplicationClockOffset(const Duration(days: 3650));
      final created = await a.checked(
        '/cloud_folder',
        query: {'action': 'create', 'name': 'Clock folder'},
      );
      final folderId = created['id'] as String;
      await waitUntil(
        () async => await folder(b, folderId) != null,
        what: 'B sees the new folder',
      );
      final moved = await a.checked(
        '/cloud_move',
        query: {'id': deferred, 'folder': folderId},
      );
      await a.checked(
        '/cloud_folder',
        query: {
          'action': 'rename',
          'id': folderId,
          'name': 'Clock folder renamed',
        },
      );
      await waitUntil(
        () async =>
            (await item(b, deferred))?['revision'] == moved['revision'] &&
            (await item(b, deferred))?['folder'] == folderId &&
            (await folder(b, folderId))?['name'] == 'Clock folder renamed',
        what: 'B sees both ordinary updates at ten years ahead',
      );
      await a.checked('/cloud_delete', query: {'id': deferred});
      await waitUntil(
        () async => await item(b, deferred) == null,
        what: 'B sees the file deleted at ten years ahead',
      );
      E2eLog.line('APPLICATION_CLOUD_METADATA_SKEW_PASS');
      await b.setApplicationClockOffset(Duration.zero);
    },
    skip: gate.skip,
  );
}
