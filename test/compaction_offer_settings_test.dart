import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/core/boot_session_clock.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/kv_log_store.dart';
import 'package:xveil/data/storage/managed_fs_contract.dart';
import 'package:xveil/domain/storage_usage.dart';
import 'package:xveil/domain/storage_compaction_policy.dart';
import 'package:xveil/domain/identity.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/providers.dart';

import 'support/fake_hv_container.dart';

/// The two knobs behind the compaction offer, and the mark that stops it
/// pestering. They live in the container rather than in device preferences,
/// because they belong to the identity that owns the data — a decoy opening on
/// the same machine must not inherit the real profile's answer.
Future<ProviderContainer> _open({
  HiddenVolumeStorage? storage,
  BootSessionClock? Function()? bootClock,
  bool measure = false,
}) async {
  // The controller boots on construction and reads device preferences on the
  // way; without these two lines the test measures a missing binding rather
  // than the settings.
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  storage ??= FakeHvContainer().storage();
  await storage.open(password: 'pw', createIfMissing: true);
  await storage.saveProfile(
    const UserProfile(displayName: 'Synthetic compaction profile'),
  );
  final container = ProviderContainer(
    overrides: [
      singleSpaceStorageProvider.overrideWithValue(storage),
      if (bootClock != null)
        compactionOfferBootClockProvider.overrideWith((_) async => bootClock()),
      if (measure) appControllerProvider.overrideWith(_MeasuredController.new),
    ],
  );
  // Settings actions are reachable after startup, not while the bootstrap's
  // preference read can still replace the controller phase underneath them.
  container.read(appControllerProvider);
  await container.read(prefsProvider.future);
  return container;
}

class _MeasuredController extends AppController {
  @override
  Future<int?> containerSizeBytes({
    void Function(ManagedFsFailure)? onAccessFailure,
    StorageUsageCancellation? cancellation,
  }) async => 40 << 30;

  @override
  bool get usesManagedStorage => false;
}

class _MeasuredStorage extends HiddenVolumeStorage {
  _MeasuredStorage(super.opener);

  @override
  Future<SlotUtilization?> containerUtilization() async =>
      const SlotUtilization(ownedChunks: 1, totalSlots: 100);
}

class _PauseAfterSettingWrite extends HiddenVolumeStorage {
  _PauseAfterSettingWrite(super.opener);

  final firstWriteFinished = Completer<void>();
  final resumeSave = Completer<void>();

  @override
  Future<void> putSetting(String key, String value) async {
    await super.putSetting(key, value);
    if (!firstWriteFinished.isCompleted) {
      firstWriteFinished.complete();
      await resumeSave.future;
    }
  }
}

void main() {
  test('one offer save stays entirely in the original hidden space', () async {
    final storage = _PauseAfterSettingWrite(FakeHvContainer().passwordOpener);
    final c = await _open(storage: storage);
    addTearDown(c.dispose);
    addTearDown(storage.close);
    final ctrl = c.read(appControllerProvider.notifier);
    final saving = ctrl.setCompactionOfferSettings(
      const CompactionOfferSettings(
        enabled: false,
        period: Duration(days: 14),
        thresholdBytes: 4 << 30,
      ),
    );
    await storage.firstWriteFinished.future;
    try {
      await storage.close();
      expect(
        await storage.open(password: 'other', createIfMissing: true),
        isTrue,
      );
    } finally {
      storage.resumeSave.complete();
    }
    await saving;
    final other = await ctrl.compactionOfferSettings();
    expect(other.enabled, isTrue);
    expect(other.period, CompactionOfferSettings.defaultPeriod);
    expect(other.thresholdBytes, CompactionOfferSettings.defaultThresholdBytes);

    await storage.close();
    expect(await storage.open(password: 'pw'), isTrue);
    final original = await ctrl.compactionOfferSettings();
    expect(original.enabled, isFalse);
    expect(original.period, const Duration(days: 14));
    expect(original.thresholdBytes, 4 << 30);
  });

  test('existing separate offer settings remain readable', () async {
    final storage = FakeHvContainer().storage();
    final c = await _open(storage: storage);
    addTearDown(c.dispose);
    addTearDown(storage.close);
    await storage.putSetting('storage.compact.offer.enabled.v1', '0');
    await storage.putSetting('storage.compact.offer.days.v1', '7');
    await storage.putSetting('storage.compact.offer.bytes.v1', '${2 << 30}');

    final ctrl = c.read(appControllerProvider.notifier);
    final legacy = await ctrl.compactionOfferSettings();
    expect(legacy.enabled, isFalse);
    expect(legacy.period, const Duration(days: 7));
    expect(legacy.thresholdBytes, 2 << 30);
    await ctrl.setCompactionOfferSettings(legacy.copyWith(enabled: true));
    final saved = await ctrl.compactionOfferSettings();
    expect(saved.enabled, isTrue);
    expect(saved.period, const Duration(days: 7));
    expect(saved.thresholdBytes, 2 << 30);
  });

  test('an untouched profile gets three days and a gigabyte', () async {
    final c = await _open();
    addTearDown(c.dispose);
    final settings = await c
        .read(appControllerProvider.notifier)
        .compactionOfferSettings();
    // Absent means default-ON: the offer exists for the person who never opens
    // these settings, which is most people.
    expect(settings.enabled, isTrue);
    expect(settings.period, const Duration(days: 3));
    expect(settings.thresholdBytes, 1 << 30);
  });

  test('both knobs survive a round trip', () async {
    final c = await _open();
    addTearDown(c.dispose);
    final ctrl = c.read(appControllerProvider.notifier);
    await ctrl.setCompactionOfferSettings(
      const CompactionOfferSettings(
        period: Duration(days: 14),
        thresholdBytes: 4 << 30,
      ),
    );
    final back = await ctrl.compactionOfferSettings();
    expect(back.period, const Duration(days: 14));
    expect(back.thresholdBytes, 4 << 30);
    expect(back.enabled, isTrue);
  });

  test('switching the offer off is remembered', () async {
    final c = await _open();
    addTearDown(c.dispose);
    final ctrl = c.read(appControllerProvider.notifier);
    await ctrl.setCompactionOfferSettings(
      const CompactionOfferSettings(enabled: false),
    );
    expect((await ctrl.compactionOfferSettings()).enabled, isFalse);
    // And back on, so "off" is a setting rather than a one-way door.
    await ctrl.setCompactionOfferSettings(
      const CompactionOfferSettings(enabled: true),
    );
    expect((await ctrl.compactionOfferSettings()).enabled, isTrue);
  });

  test('a period under a day is stored as a day, not as zero', () async {
    // Duration.inDays truncates, so an hour would persist as "0" and read back
    // as the default — a setting that silently ignores what it was given.
    final c = await _open();
    addTearDown(c.dispose);
    final ctrl = c.read(appControllerProvider.notifier);
    await ctrl.setCompactionOfferSettings(
      const CompactionOfferSettings(period: Duration(hours: 5)),
    );
    expect((await ctrl.compactionOfferSettings()).period, const Duration(days: 1));
  });

  test('the offer clock starts when it is SHOWN, not when it is accepted', () async {
    final c = await _open();
    addTearDown(c.dispose);
    final ctrl = c.read(appControllerProvider.notifier);
    expect(await ctrl.lastCompactionOfferAt(), isNull);

    final shown = DateTime(2026, 8, 10, 9, 30);
    await ctrl.noteCompactionOffered(at: shown);
    final back = await ctrl.lastCompactionOfferAt();
    expect(back, isNotNull);
    expect(back!.millisecondsSinceEpoch, shown.millisecondsSinceEpoch);

    // Declining IS an answer: the verdict must now hold its tongue for the
    // whole period, however much there is to reclaim.
    final settings = await ctrl.compactionOfferSettings();
    expect(
      compactionOfferVerdict(
        estimate: const CompactionEstimate(
          fileBytes: 40 << 30,
          liveBytes: 1 << 20,
          identitiesCounted: 1,
          identitiesKnown: 1,
        ),
        settings: settings,
        now: shown.add(const Duration(days: 2, hours: 23)),
        lastOfferedAt: back,
      ),
      CompactionOfferVerdict.tooSoon,
    );
  });

  test(
    'offer period survives restart and calendar corrections on one boot',
    () async {
      final storage = _MeasuredStorage(FakeHvContainer().passwordOpener);
      var uptime = const Duration(days: 1);
      BootSessionClock boot() => BootSessionClock('a' * 64, () => uptime);
      final c = await _open(storage: storage, bootClock: boot, measure: true);
      final ctrl = c.read(appControllerProvider.notifier);
      final shown = DateTime.utc(2026, 12, 10);
      await ctrl.noteCompactionOffered(at: shown);
      expect(
        (await ctrl.lastCompactionOfferAt())?.millisecondsSinceEpoch,
        shown.millisecondsSinceEpoch,
      );
      c.dispose();
      await storage.close();

      final reopened = await _open(
        storage: storage,
        bootClock: boot,
        measure: true,
      );
      addTearDown(reopened.dispose);
      addTearDown(storage.close);
      final current = reopened.read(appControllerProvider.notifier);
      final intervals = [
        const Duration(minutes: 2),
        const Duration(hours: 1),
        const Duration(days: 1),
        const Duration(days: 365),
        const Duration(days: 3650),
      ];
      uptime += const Duration(days: 3) - const Duration(microseconds: 1);
      for (final interval in intervals) {
        for (final direction in [-1, 1]) {
          expect(
            (await current.compactionOffer(
              now: shown.add(interval * direction),
            ))?.verdict,
            CompactionOfferVerdict.tooSoon,
          );
        }
      }
      uptime += const Duration(microseconds: 1);
      for (final interval in intervals) {
        for (final direction in [-1, 1]) {
          expect(
            (await current.compactionOffer(
              now: shown.add(interval * direction),
            ))?.verdict,
            CompactionOfferVerdict.offer,
          );
        }
      }
      expect(
        (await current.lastCompactionOfferAt())?.millisecondsSinceEpoch,
        shown.millisecondsSinceEpoch,
      );
    },
  );

  test(
    'legacy stamp and new-boot fallback keep the original calendar date',
    () async {
      final storage = _MeasuredStorage(FakeHvContainer().passwordOpener);
      var marker = 'a' * 64;
      var uptime = const Duration(days: 1);
      BootSessionClock boot() => BootSessionClock(marker, () => uptime);
      final c = await _open(storage: storage, bootClock: boot, measure: true);
      final ctrl = c.read(appControllerProvider.notifier);
      final shown = DateTime.utc(2026, 12, 10);
      await storage.putSetting(
        'storage.compact.offer.shown.v1',
        '${shown.millisecondsSinceEpoch}',
      );
      expect(
        (await ctrl.compactionOffer(
          now: shown.add(const Duration(days: 1)),
        ))?.verdict,
        CompactionOfferVerdict.tooSoon,
      );
      await ctrl.noteCompactionOffered(at: shown);
      c.dispose();
      await storage.close();

      marker = 'b' * 64;
      uptime = const Duration(days: 20);
      final reopened = await _open(
        storage: storage,
        bootClock: boot,
        measure: true,
      );
      addTearDown(reopened.dispose);
      addTearDown(storage.close);
      final current = reopened.read(appControllerProvider.notifier);
      // A different boot cannot borrow the previous boot's uptime.
      expect(
        (await current.compactionOffer(
          now: shown.add(const Duration(days: 1)),
        ))?.verdict,
        CompactionOfferVerdict.tooSoon,
      );
      expect(
        (await current.compactionOffer(
          now: shown.subtract(const Duration(days: 3650)),
        ))?.verdict,
        CompactionOfferVerdict.offer,
      );
      expect(
        (await current.lastCompactionOfferAt())?.millisecondsSinceEpoch,
        shown.millisecondsSinceEpoch,
      );
    },
  );

  test('asking before there is a container answers null, not an exception', () async {
    // The settings screen and the unlock path can both reach this before a
    // store exists. Silence is the only honest answer there — and it must be
    // an answer, not a crash, because the offer is meant to be asked about
    // freely rather than guarded by every caller.
    final c = await _open();
    addTearDown(c.dispose);
    expect(
      await c.read(appControllerProvider.notifier).compactionOffer(),
      isNull,
    );
  });

  test('compacting with an empty roster is refused, not attempted', () async {
    // compact_known KEEPS the spaces it is given passwords for and drops every
    // other one. An empty roster is therefore not a no-op: it is "delete every
    // identity in this container", and it must never reach the FFI.
    final c = await _open();
    addTearDown(c.dispose);
    await expectLater(
      c.read(appControllerProvider.notifier).compactStorageKeeping(
        roster: CompactionRoster(),
        reopenWith: 'pw',
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('a wrong password opens nothing and claims nothing', () async {
    // The screen shows an identity for every password that opened one. A probe
    // that reported a name it did not read would put a stranger's identity on
    // that list, and compaction keeps exactly what the list says.
    final c = await _open();
    addTearDown(c.dispose);
    final ctrl = c.read(appControllerProvider.notifier);
    await ctrl.beginCompactionCollection();
    final probe = await ctrl.probeCompactionIdentity('not-the-password');
    expect(probe.opened, isFalse);
    expect(probe.isMaster, isFalse);
    expect(probe.displayName, isNull);
    expect(probe.username, isNull);
    expect(probe.subordinates, isEmpty);
  });

  test('the right password opens, and a lone space is not a master', () async {
    final c = await _open();
    addTearDown(c.dispose);
    final ctrl = c.read(appControllerProvider.notifier);
    // The fixture container was created with this password and holds no roster.
    await ctrl.beginCompactionCollection();
    final probe = await ctrl.probeCompactionIdentity('pw');
    expect(probe.opened, isTrue);
    expect(
      probe.isMaster,
      isFalse,
      reason: 'no roster means nothing else comes with this password',
    );
    expect(probe.subordinates, isEmpty);
  });

  test('changing your mind puts the app back, not into limbo', () async {
    // The dialog asks for several passwords, so the most likely outcome is a
    // person deciding not to bother. Teardown has already happened by then —
    // session down, node stopped, container closed — and nothing else will
    // reopen it. A cancel that forgets leaves the app locked out of its own
    // storage with no error to explain why.
    final c = await _open();
    addTearDown(c.dispose);
    final ctrl = c.read(appControllerProvider.notifier);

    await ctrl.beginCompactionCollection();
    // The store is closed now: a probe with the RIGHT password still opens it,
    // which is the whole reason the teardown happens first.
    expect((await ctrl.probeCompactionIdentity('pw')).opened, isTrue);

    await ctrl.cancelCompactionCollection('pw');
    // Assert a WRITE, not a read. Reading settings swallows failure and answers
    // with defaults, so it succeeds on a closed store too — the first version
    // of this test passed with the cancel gutted to a no-op, which is the exact
    // near-miss this comment exists to prevent. A write has nowhere to hide.
    await ctrl.setCompactionOfferSettings(
      const CompactionOfferSettings(period: Duration(days: 7)),
    );
    expect((await ctrl.compactionOfferSettings()).period,
        const Duration(days: 7));
  });
}
