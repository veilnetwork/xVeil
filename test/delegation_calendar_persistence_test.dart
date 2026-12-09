import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/data/storage/profile_preferences.dart';
import 'package:xveil/state/device_delegation_health.dart'
    show persistentDelegationCalendarGuard, delegationCalendarWitnessPreference;
import 'package:xveil/state/device_settings_sync.dart'
    show storedDeviceSyncPreferences;
import 'package:xveil/core/boot_session_clock.dart';
import 'package:xveil/core/delegation_calendar_guard.dart';

void main() {
  final base = DateTime.utc(2026, 12, 9, 10);
  const bootAge = Duration(hours: 100);
  final marker = 'a' * 64;
  for (final offset in [
    const Duration(minutes: 2),
    const Duration(hours: 1),
    const Duration(days: 1),
    const Duration(days: 365),
    const Duration(days: 3650),
  ]) {
    for (final sign in [-1, 1]) {
      test(
        'same boot retains calendar witness across restart ${offset * sign}',
        () async {
          var wall = base;
          var uptime = bootAge;
          var processAge = Duration.zero;
          String? saved;
          var writes = 0;
          final store = DelegationCalendarWitnessStore(
            read: () => saved,
            write: (value) async {
              writes++;
              saved = value;
              return true;
            },
          );
          DelegationCalendarGuard launch() => DelegationCalendarGuard(
            wall: () => wall,
            elapsed: () => processAge,
            store: Future.value(store),
            bootClock: () async => BootSessionClock(marker, () => uptime),
          );
          final first = launch();
          expect(
            first.continuous,
            isFalse,
            reason: 'no decision before local evidence is read',
          );
          await first.ready;
          await pumpEventQueue();
          expect(first.continuous, isTrue);
          expect(writes, 1);
          final original = saved;

          const downtime = Duration(hours: 10);
          uptime += downtime;
          wall = base.add(downtime + offset * sign);
          processAge = Duration.zero;
          final second = launch();
          await second.ready;
          expect(second.continuous, isFalse);
          expect(
            saved,
            original,
            reason: 'a discrepancy must not replace earlier evidence',
          );
          expect(writes, 1);

          final displayed = second.read();
          processAge += const Duration(seconds: 30);
          uptime += const Duration(seconds: 30);
          wall = wall.add(const Duration(minutes: 5));
          expect(second.confirm(displayed), isFalse);
          expect(second.continuous, isFalse);
          expect(second.confirm(second.read()), isTrue);
          await pumpEventQueue();
          expect(writes, 2);
          expect(saved, isNot(original));
          expect(second.continuous, isTrue);

          processAge = Duration.zero;
          final third = launch();
          await third.ready;
          expect(third.continuous, isTrue);
          expect(writes, 2);
        },
      );
    }
  }

  test(
    'unchanged same boot and normal clock progress need no confirmation',
    () async {
      var wall = base;
      var uptime = bootAge;
      var processAge = Duration.zero;
      String? saved;
      final store = DelegationCalendarWitnessStore(
        read: () => saved,
        write: (value) async {
          saved = value;
          return true;
        },
      );
      DelegationCalendarGuard launch() => DelegationCalendarGuard(
        wall: () => wall,
        elapsed: () => processAge,
        store: Future.value(store),
        bootClock: () async => BootSessionClock(marker, () => uptime),
      );
      await launch().ready;
      await pumpEventQueue();
      wall = wall.add(const Duration(hours: 3));
      uptime += const Duration(hours: 3);
      final guard = launch();
      await guard.ready;
      expect(guard.continuous, isTrue);
    },
  );

  test('a different boot never compares incomparable uptimes', () async {
    var saved = DelegationCalendarWitness(marker, (
      wall: base,
      elapsed: bootAge,
    )).encode();
    final guard = DelegationCalendarGuard(
      wall: () => base.add(const Duration(hours: 1)),
      elapsed: () => Duration.zero,
      store: Future.value(
        DelegationCalendarWitnessStore(
          read: () => saved,
          write: (value) async {
            saved = value;
            return true;
          },
        ),
      ),
      bootClock: () async =>
          BootSessionClock('b' * 64, () => const Duration(minutes: 10)),
    );
    await guard.ready;
    await pumpEventQueue();
    expect(
      guard.continuous,
      isTrue,
      reason: 'new boot uses unverified process baseline, not old uptime',
    );
    expect(DelegationCalendarWitness.decode(saved)?.marker, 'b' * 64);
  });

  test(
    'corrupt or regressed same-boot observation requires confirmation',
    () async {
      for (final witness in [
        'invalid',
        DelegationCalendarWitness(marker, (
          wall: base,
          elapsed: bootAge,
        )).encode(),
      ]) {
        final guard = DelegationCalendarGuard(
          wall: () => base,
          elapsed: () => Duration.zero,
          store: Future.value(
            DelegationCalendarWitnessStore(
              read: () => witness,
              write: (_) async => true,
            ),
          ),
          bootClock: () async =>
              BootSessionClock(marker, () => const Duration(minutes: 10)),
        );
        await guard.ready;
        expect(guard.continuous, isFalse);
        expect(guard.confirm(guard.read()), isTrue);
        expect(guard.continuous, isTrue);
      }
    },
  );

  test('unsupported boot evidence preserves process continuity only', () async {
    var wall = base;
    final guard = DelegationCalendarGuard(
      wall: () => wall,
      elapsed: () => Duration.zero,
      store: Future.value(
        DelegationCalendarWitnessStore(
          read: () => null,
          write: (_) async => throw StateError('unreachable'),
        ),
      ),
      bootClock: () async => null,
    );
    await guard.ready;
    expect(guard.continuous, isTrue);
    wall = wall.add(const Duration(hours: 1));
    expect(guard.continuous, isFalse);
  });

  test(
    'profile preference adapter keeps the witness local to its owner',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await profilePreferences();
      final initial = persistentDelegationCalendarGuard(
        Future.value(prefs),
        wall: () => base,
        elapsed: () => Duration.zero,
        bootClock: () async => BootSessionClock(marker, () => bootAge),
      );
      await initial.ready;
      await pumpEventQueue();
      final encoded = prefs.getString(delegationCalendarWitnessPreference);
      expect(DelegationCalendarWitness.decode(encoded!)?.marker, marker);
      expect(
        storedDeviceSyncPreferences(prefs),
        isNot(contains(delegationCalendarWitnessPreference)),
      );
      final reopened = persistentDelegationCalendarGuard(
        profilePreferences(),
        wall: () => base.add(const Duration(hours: 1)),
        elapsed: () => Duration.zero,
        bootClock: () async => BootSessionClock(marker, () => bootAge),
      );
      await reopened.ready;
      expect(reopened.continuous, isFalse);
      expect(prefs.getString(delegationCalendarWitnessPreference), encoded);
      SharedPreferences.setMockInitialValues({});
      final newPrefs = await profilePreferences();
      expect(newPrefs.getString(delegationCalendarWitnessPreference), isNull);
      expect(reopened.confirm(reopened.read()), isTrue);
      await pumpEventQueue();
      expect(newPrefs.getString(delegationCalendarWitnessPreference), isNull);
    },
  );

  test('renewal cannot race asynchronous local witness loading', () async {
    final pending = Completer<DelegationCalendarWitnessStore>();
    final guard = DelegationCalendarGuard(
      wall: () => base.add(const Duration(hours: 1)),
      elapsed: () => Duration.zero,
      store: pending.future,
      bootClock: () async => BootSessionClock(marker, () => bootAge),
    );
    expect(guard.continuous, isFalse);
    expect(guard.confirm(guard.read()), isFalse);
    pending.complete(
      DelegationCalendarWitnessStore(
        read: () => DelegationCalendarWitness(marker, (
          wall: base,
          elapsed: bootAge,
        )).encode(),
        write: (_) async => false,
      ),
    );
    await guard.ready;
    expect(guard.continuous, isFalse);
  });
}
