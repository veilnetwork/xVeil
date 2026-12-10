import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hidden_volume/hidden_volume.dart' as hv;
import 'package:xveil/core/boot_session_clock_native.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/hv_kv_log_store.dart';
import 'package:xveil/data/storage/hv_native.dart';
import 'package:xveil/data/storage/local_history_retention_clock.dart';
import 'package:xveil/data/storage/local_notification_clock.dart';
import 'package:xveil/data/transport/loopback_transport.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/clear_policy.dart';
import 'package:xveil/domain/contact_preferences.dart';
import 'package:xveil/state/messaging.dart';

import 'support/clock_stand_cases.dart';

void main() {
  final peer = NodeId(Uint8List.fromList(List.filled(32, 7)));
  final reference = DateTime.utc(2026, 12, 10);
  var wall = reference;
  var uptime = const Duration(hours: 3);
  var marker = 'a';
  LocalHistoryRetentionClock clock() => LocalHistoryRetentionClock(
    wallClock: () => wall,
    bootClock: BootSessionClock(marker * 64, () => uptime),
  );

  setUp(() {
    wall = reference;
    uptime = const Duration(hours: 3);
    marker = 'a';
  });

  final nativePath = Platform.environment['XVEIL_HV_DYLIB'];
  for (final native in [false, true]) {
    test(
      'local contact mute duration across jumps and reopen (native: $native)',
      () async {
        Future<HiddenVolumeStorage> Function() open;
        if (native) {
          expect(ensureHiddenVolumeLoaded(dylibPath: nativePath), isTrue);
          final dir = await Directory.systemTemp.createTemp(
            'xveil-mute-clock-',
          );
          addTearDown(() => dir.delete(recursive: true));
          final path = '${dir.path}/mute.hv';
          const password = 'local-mute-fixture';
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
        await storage.upsertContact(Contact(nodeId: peer));

        final transport = LoopbackTransport();
        addTearDown(transport.dispose);
        final service = MessagingService(
          transport,
          storage,
          now: () => wall,
          notificationClock: clock(),
        );
        addTearDown(service.dispose);
        final until = reference.add(const Duration(hours: 8));
        await service.setContactMutedUntil(
          peer,
          until,
          mode: NotificationMuteMode.mentionsOnly,
        );
        final first = (await storage.getContact(peer))!;
        expect(first.localMuteDeadline, isNotNull);
        expect(
          first.mutedUntil!.millisecondsSinceEpoch,
          until.millisecondsSinceEpoch,
        );
        // The actual durable preference journal carries only portable fields.
        final prefs =
            (await storage.pendingContactPreferences()).single.payload;
        expect(prefs, contactPrefsPayload(first));
        expect(prefs['mutedMs'], until.millisecondsSinceEpoch);
        expect(jsonEncode(prefs), isNot(contains(marker * 64)));

        for (final seconds in clockStandOffsets) {
          wall = reference.add(Duration(seconds: seconds));
          final contact = (await storage.getContact(peer))!;
          expect(
            contact.notificationModeAt(wall),
            NotificationMuteMode.mentionsOnly,
          );
          expect(
            contact.notificationPolicy.displayUntilAt(wall),
            wall.add(const Duration(hours: 8)),
          );
          expect(contact.muted, isTrue);
          expect(
            first.notificationModeAt(wall),
            NotificationMuteMode.mentionsOnly,
          );
        }
        await service.setContactName(peer, 'Renamed');
        expect(
          await service.applyMirroredContact(
            peer: peer,
            name: 'Mirrored rename',
            mutedUntilMs: until.millisecondsSinceEpoch,
            notificationMuteMode: NotificationMuteMode.mentionsOnly,
            pinned: true,
            archived: false,
            allowPeerDelete: true,
            clearPolicy: kDefaultClearRequestPolicy,
          ),
          isTrue,
        );
        uptime += const Duration(hours: 7);
        wall = reference.subtract(const Duration(days: 3650));
        final renamed = (await storage.getContact(peer))!;
        expect(renamed.name, 'Mirrored rename');
        expect(
          renamed.notificationPolicy.displayUntilAt(wall),
          wall.add(const Duration(hours: 1)),
        );
        await service.dispose();
        await storage.close();
        storage = await open();
        final reopened = (await storage.getContact(peer))!;
        expect(
          reopened.notificationPolicy.displayUntilAt(wall),
          wall.add(const Duration(hours: 1)),
        );
        uptime += const Duration(hours: 1);
        expect(reopened.notificationModeAt(wall), NotificationMuteMode.all);
        expect(reopened.muted, isFalse);
        expect(
          (await storage.getContact(peer))!.notificationModeAt(wall),
          NotificationMuteMode.all,
        );
        await storage.close();
        storage = await open();
        expect(
          (await storage.getContact(peer))!.notificationModeAt(wall),
          NotificationMuteMode.all,
        );

        // An unrelated boot is not elapsed evidence. Legacy interpretation
        // remains available rather than inventing time across power-off.
        await storage.close();
        marker = 'b';
        uptime = Duration.zero;
        wall = until.add(const Duration(minutes: 1));
        storage = await open();
        expect(
          (await storage.getContact(peer))!.notificationModeAt(wall),
          NotificationMuteMode.all,
        );
      },
      skip: native && (nativePath == null || nativePath.isEmpty),
    );
  }

  test(
    'new selections replace local evidence; changed mirrored settings keep old wire semantics',
    () async {
      final storage = HiddenVolumeStorage.fromStore(
        FakeKvLogStore(),
        retentionClock: clock(),
      );
      addTearDown(storage.close);
      await storage.upsertContact(Contact(nodeId: peer));
      final transport = LoopbackTransport();
      addTearDown(transport.dispose);
      final service = MessagingService(
        transport,
        storage,
        now: () => wall,
        notificationClock: clock(),
      );
      addTearDown(service.dispose);
      final until = wall.add(const Duration(hours: 1));
      await service.setContactMutedUntil(peer, until);
      uptime += const Duration(hours: 1);
      wall = reference.subtract(const Duration(days: 1));
      expect(
        (await storage.getContact(peer))!.notificationModeAt(wall),
        NotificationMuteMode.all,
      );

      // An explicit re-selection of exactly the same calendar end is a new
      // local duration, whereas unrelated edits and identical mirrors are not.
      await service.setContactMutedUntil(peer, until);
      expect(
        (await storage.getContact(peer))!.notificationModeAt(wall),
        NotificationMuteMode.none,
      );
      expect(
        await service.applyMirroredContact(
          peer: peer,
          name: null,
          mutedUntilMs: until.millisecondsSinceEpoch + 1,
          notificationMuteMode: NotificationMuteMode.mentionsOnly,
          pinned: false,
          archived: false,
          allowPeerDelete: true,
          clearPolicy: kDefaultClearRequestPolicy,
        ),
        isTrue,
      );
      final mirrored = (await storage.getContact(peer))!;
      expect(mirrored.localMuteDeadline, isNull);
      expect(
        mirrored.notificationModeAt(wall),
        NotificationMuteMode.mentionsOnly,
      );
      wall = until.add(const Duration(seconds: 1));
      expect(mirrored.notificationModeAt(wall), NotificationMuteMode.all);
      await service.setContactMuted(peer, true);
      expect((await storage.getContact(peer))!.muted, isTrue);
      await service.setContactMuted(peer, false);
      expect((await storage.getContact(peer))!.muted, isFalse);
    },
  );

  test(
    'an unavailable native boot reader retains the process-local duration',
    () {
      final fallback = LocalHistoryRetentionClock(
        wallClock: () => wall,
        bootClock: BootSessionClock('c' * 64, () => null),
      );
      final local = LocalNotificationClock(fallback);
      final until = wall.add(const Duration(hours: 1));
      final deadline = local.capture(until, NotificationMuteMode.none)!;
      final contact = Contact(
        nodeId: peer,
        mutedUntil: until,
        localMuteDeadline: deadline,
      );
      for (final seconds in clockStandOffsets) {
        wall = reference.add(Duration(seconds: seconds));
        expect(contact.notificationModeAt(wall), NotificationMuteMode.none);
      }
      // A facade reopening within this process can still interpret its process
      // marker; the marker will not match another application process.
      final restored = LocalNotificationClock(fallback).restore(
        LocalNotificationClock.encode(deadline),
        until,
        NotificationMuteMode.none,
      );
      expect(restored?.remaining(), isNotNull);
      wall = until.add(const Duration(hours: 1));
      final expired = local.capture(until, NotificationMuteMode.none)!;
      wall = reference.subtract(const Duration(days: 3650));
      expect(
        contact.copyWith(localMuteDeadline: expired).notificationModeAt(wall),
        NotificationMuteMode.all,
      );
    },
  );

  test('storage evidence is bound to the selected date and mode', () {
    final local = LocalNotificationClock(clock());
    final until = wall.add(const Duration(hours: 1));
    final captured = local.capture(until, NotificationMuteMode.none)!;
    final encoded = LocalNotificationClock.encode(captured);
    expect(
      local.restore(encoded, until, NotificationMuteMode.mentionsOnly),
      isNull,
    );
    expect(
      local.restore(
        encoded,
        until.add(const Duration(seconds: 1)),
        NotificationMuteMode.none,
      ),
      isNull,
    );
    expect(
      local.restore(
        {'until': until.millisecondsSinceEpoch, 'mode': 'none'},
        until,
        NotificationMuteMode.none,
      ),
      isNull,
    );
  });
}
