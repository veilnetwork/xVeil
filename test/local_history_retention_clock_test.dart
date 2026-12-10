import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hidden_volume/hidden_volume.dart' as hv;
import 'package:xveil/core/boot_session_clock_native.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/hv_kv_log_store.dart';
import 'package:xveil/data/storage/hv_native.dart';
import 'package:xveil/data/storage/local_history_retention_clock.dart';
import 'package:xveil/data/storage/message_batch_store.dart';
import 'package:xveil/domain/chat.dart';

import 'support/clock_stand_cases.dart';

void main() {
  final peer = NodeId(Uint8List.fromList(List.filled(32, 7)));
  final reference = DateTime.utc(2026, 12, 10);
  var wall = reference;
  var uptime = const Duration(hours: 3);
  LocalHistoryRetentionClock clock([String marker = 'a']) =>
      LocalHistoryRetentionClock(
        wallClock: () => wall,
        bootClock: BootSessionClock(marker * 64, () => uptime),
      );

  Message row(String id, {DateTime? date, int? seq}) => Message(
    id: id,
    conversationId: peer.hex,
    direction: MessageDirection.outgoing,
    body: id,
    author: 'local',
    seq: seq,
    timestamp: date ?? wall,
  );

  setUp(() {
    wall = reference;
    uptime = const Duration(hours: 3);
  });

  final nativePath = Platform.environment['XVEIL_HV_DYLIB'];
  for (final native in [false, true]) {
    test(
      'ordinary original posts retain their elapsed age across corrections '
      'and storage reopen (native: $native)',
      () async {
        Future<HiddenVolumeStorage> Function() open;
        if (native) {
          expect(ensureHiddenVolumeLoaded(dylibPath: nativePath), isTrue);
          final dir = await Directory.systemTemp.createTemp('xveil-retention-');
          addTearDown(() => dir.delete(recursive: true));
          final path = '${dir.path}/retention.hv';
          const password = 'local-retention-fixture';
          HvKvLogStore(
            hv.HvSpace.create(
              path: path,
              password: Uint8List.fromList(utf8.encode(password)),
              argon: hv.ArgonPreset.light,
            ),
          ).close();
          open = () async {
            final storage = HiddenVolumeStorage.async(
              workerSpaceOpener(path),
              retentionClock: clock(),
            );
            expect(await storage.open(password: password), isTrue);
            return storage;
          };
        } else {
          final backing = FakeKvLogStore();
          open = () async =>
              HiddenVolumeStorage.fromStore(backing, retentionClock: clock());
        }
        var storage = await open();
        addTearDown(() => storage.close());

        // A local allocation, an explicit-sequence append and a history batch all
        // use the same original-post observation. Old imported rows remain old.
        await storage.appendMessage(
          row('old', date: wall.subtract(const Duration(days: 2))),
        );
        await storage.appendMessage(row('original'));
        await storage.appendMessage(row('positioned', seq: 10));
        expect(
          await storage.appendMissingMessageBatch([
            row('prepared', seq: 11),
          ], beforeCommit: () async {}),
          [PreparedMessageWrite.appended],
        );
        expect(await storage.pruneConversation(peer, 1), 1);
        await storage.editMessage(peer.hex, 'original', 'edited');
        expect(await storage.loadEventsSince(peer.hex, 'local', 0), isNotEmpty);

        for (var i = 0; i < clockStandOffsets.length; i++) {
          final offset = clockStandOffsets.elementAt(i);
          wall = reference.add(Duration(seconds: offset));
          expect(
            await storage.pruneConversation(peer, 1),
            0,
            reason: '$offset',
          );
          await storage.appendMessage(row('after-$offset'));
        }

        // A new facade restores observations rather than depending on RAM state.
        await storage.close();
        wall = reference.add(const Duration(days: 3650));
        storage = await open();
        expect(await storage.pruneConversation(peer, 1), 0);
        final retained = await storage.loadMessages(peer.hex);
        expect(retained.length, 3 + clockStandOffsets.length);
        expect(
          retained
              .firstWhere((m) => m.id == 'original')
              .timestamp
              .millisecondsSinceEpoch,
          reference.millisecondsSinceEpoch,
        );
        expect(retained.firstWhere((m) => m.id == 'original').body, 'edited');

        // At the exact existing strictly-before boundary the posts still exist.
        uptime += const Duration(days: 1);
        wall = reference.subtract(const Duration(days: 3650));
        expect(await storage.pruneConversation(peer, 1), 0);
        uptime += const Duration(milliseconds: 1);
        expect(await storage.pruneConversation(peer, 1), retained.length);
        expect(await storage.loadMessages(peer.hex), isEmpty);
        expect(await storage.isMessageDeleted(peer.hex, 'original'), isTrue);
        expect(await storage.loadMessageHistory(peer.hex, 'original'), isEmpty);
      },
      skip: native && (nativePath == null || nativePath.isEmpty)
          ? 'set XVEIL_HV_DYLIB to the qualified library'
          : false,
    );
  }

  test(
    'a warm fold compacts old boot observations into one unavailable witness',
    () {
      final before = clock();
      final original = before.observe()!;
      final live = before.compactObservation(original.toJson())!;
      final other = clock('b');
      final retired = other.compactObservation(original.toJson())!;
      uptime += const Duration(minutes: 1);
      final another = before.observe()!;
      expect(
        identical(retired, other.compactObservation(another.toJson())),
        isTrue,
      );
      wall = reference.add(const Duration(days: 3650));
      expect(
        before.sample().expired(reference, const Duration(days: 1), live),
        isFalse,
      );
      expect(
        other.sample().expired(reference, const Duration(days: 1), retired),
        isTrue,
      );
      uptime += const Duration(days: 1);
      wall = reference.subtract(const Duration(days: 3650));
      expect(
        before.sample().expired(reference, const Duration(days: 1), live),
        isTrue,
      );
    },
  );

  test('an unmatched boot keeps the existing calendar fallback and explicit '
      'calendar cutoff remains separate', () async {
    final backing = FakeKvLogStore();
    var storage = HiddenVolumeStorage.fromStore(
      backing,
      retentionClock: clock(),
    );
    addTearDown(() => storage.close());
    await storage.appendMessage(row('a'));
    await storage.appendMessage(row('b'));
    await storage.appendMessage(
      row('older', date: reference.subtract(const Duration(milliseconds: 1))),
    );
    wall = wall.add(const Duration(days: 2));
    expect(await storage.pruneConversation(peer, 1), 0);
    // A specific calendar cutoff still applies exactly as requested, without
    // looking at the local housekeeping age witness.
    expect(await storage.pruneConversationBefore(peer, reference), 1);
    await storage.close();
    storage = HiddenVolumeStorage.fromStore(
      backing,
      retentionClock: clock('b'),
    );
    expect(await storage.pruneConversation(peer, 1), 2);
  });
}
