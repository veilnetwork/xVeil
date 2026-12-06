import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/state/background_node_controller.dart';
import 'package:xveil/state/providers.dart';

class _ChoicePreferences implements SharedPreferences {
  _ChoicePreferences(this.durable);
  bool? durable;
  final writes = <bool>[];
  Future<bool> Function(bool)? onWrite;

  @override
  bool? getBool(String key) => durable;

  @override
  Future<bool> setBool(String key, bool value) async {
    expect(key, kKeepNodeBackgroundPrefKey);
    writes.add(value);
    final accepted = await onWrite?.call(value) ?? true;
    if (accepted) durable = value;
    return accepted;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'timed out background start keeps ownership and applies final stop later',
    () async {
      SharedPreferences.setMockInitialValues({'keep_node_background': true});
      final entered = Completer<void>(), gate = Completer<void>();
      var stops = 0;
      final c = ProviderContainer(
        overrides: [
          backgroundServiceProvider.overrideWithValue(
            BackgroundServiceActions(
              start: () {
                entered.complete();
                return gate.future;
              },
              stop: () async {
                stops++;
              },
            ),
          ),
        ],
      );
      addTearDown(c.dispose);
      final ctrl = c.read(backgroundNodeProvider.notifier);
      await runZoned(
        () async {
          final boot = ctrl.applyIfNodeUp(nodeUp: true);
          final bootError = expectLater(boot, throwsA(isA<TimeoutException>()));
          await entered.future.timeout(const Duration(seconds: 2));
          final disabling = ctrl.set(false);
          final stopError = expectLater(
            disabling,
            throwsA(isA<TimeoutException>()),
          );
          try {
            await Future.wait([bootError, stopError]);
            expect(stops, 0);
            expect(c.read(backgroundNodeProvider), false);
          } finally {
            gate.complete();
            await pumpEventQueue();
            expect(stops, 1);
          }
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (_, p, z, d, c) => p.createTimer(
            z,
            d == kBackgroundCommandTimeout
                ? const Duration(milliseconds: 50)
                : d,
            c,
          ),
        ),
      );
    },
  );

  group('background choice persistence', () {
    ProviderContainer containerFor(_ChoicePreferences prefs,
        {Future<void> Function()? stop}) {
      final c = ProviderContainer(overrides: [
        prefsProvider.overrideWith((_) async => prefs),
        backgroundServiceProvider.overrideWithValue(
          BackgroundServiceActions(start: () async {}, stop: stop ?? () async {}),
        ),
      ]);
      addTearDown(c.dispose);
      return c;
    }

    test('failed save still applies OFF and reports that it was not remembered',
        () async {
      final prefs = _ChoicePreferences(true)..onWrite = (_) async => false;
      var stops = 0;
      final c = containerFor(prefs, stop: () async { stops++; });
      final ctrl = c.read(backgroundNodeProvider.notifier);
      await expectLater(ctrl.set(false),
        throwsA(isA<BackgroundPreferenceWriteFailed>()));
      expect(c.read(backgroundNodeProvider), false);
      expect(stops, 1);
      expect(prefs.durable, true,
        reason: 'the prior durable choice is not silently claimed changed');
    });

    test('a delayed ON write cannot overtake a later OFF', () async {
      final entered = Completer<void>();
      final gate = Completer<bool>();
      final prefs = _ChoicePreferences(false)..onWrite = (value) {
        if (value) {
          entered.complete();
          return gate.future;
        }
        return Future.value(true);
      };
      final c = containerFor(prefs);
      final ctrl = c.read(backgroundNodeProvider.notifier);
      final enabling = ctrl.set(true);
      await entered.future;
      final disabling = ctrl.set(false);
      await pumpEventQueue();
      expect(prefs.writes, [true]);
      expect(c.read(backgroundNodeProvider), false);
      gate.complete(true);
      await Future.wait([enabling, disabling]);
      expect(prefs.writes, [true, false]);
      expect(prefs.durable, false);
    });

    test('a timed out write keeps its queue position and later OFF is retried',
        () async {
      final entered = Completer<void>();
      final gate = Completer<bool>();
      final prefs = _ChoicePreferences(false)..onWrite = (value) {
        if (value) {
          entered.complete();
          return gate.future;
        }
        return Future.value(true);
      };
      var stops = 0;
      final c = containerFor(prefs, stop: () async { stops++; });
      final ctrl = c.read(backgroundNodeProvider.notifier);
      await runZoned(() async {
        final enable = expectLater(ctrl.set(true),
          throwsA(isA<BackgroundPreferenceWriteFailed>()));
        await entered.future;
        await enable;
        try {
          await expectLater(ctrl.set(false),
            throwsA(isA<BackgroundPreferenceWriteFailed>()));
          expect(c.read(backgroundNodeProvider), false);
          expect(stops, 1);
          expect(prefs.writes, [true]);
        } finally {
          gate.complete(true);
        }
        await pumpEventQueue();
        expect(prefs.writes, [true, false]);
        expect(prefs.durable, false);
      }, zoneSpecification: ZoneSpecification(
        createTimer: (_, parent, zone, duration, callback) =>
            parent.createTimer(zone,
              duration == kBackgroundCommandTimeout
                  ? const Duration(milliseconds: 35) : duration,
              callback),
      ));
    });
  });

  test('background status distinguishes actual service and OS policy', () {
    expect(
      classifyBackgroundNode({
        'serviceForeground': false,
        'wakeLockHeld': true,
      }),
      BackgroundNodeHealth.inactive,
    );
    expect(
      classifyBackgroundNode({
        'serviceForeground': true,
        'wakeLockHeld': false,
      }),
      BackgroundNodeHealth.inactive,
    );
    expect(
      classifyBackgroundNode({
        'serviceForeground': true,
        'wakeLockHeld': true,
        'batteryExempt': false,
      }),
      BackgroundNodeHealth.restricted,
    );
    expect(
      classifyBackgroundNode({
        'serviceForeground': true,
        'wakeLockHeld': true,
        'batteryExempt': true,
      }),
      BackgroundNodeHealth.running,
    );
    expect(
      classifyBackgroundNode({
        'serviceForeground': true,
        'wakeLockHeld': true,
        'nodeRetentionActive': false,
      }),
      BackgroundNodeHealth.inactive,
    );
    expect(classifyBackgroundNode(null), BackgroundNodeHealth.unknown);
  });
  test(
    'resume repairs only missing opted-in service, not active calls or changed preference',
    () async {
      SharedPreferences.setMockInitialValues({});
      var starts = 0;
      var health = BackgroundNodeHealth.inactive;
      Completer<BackgroundNodeHealth>? gate;
      final c = ProviderContainer(
        overrides: [
          backgroundServiceProvider.overrideWithValue(
            BackgroundServiceActions(
              start: () async {
                starts++;
              },
              stop: () async {},
            ),
          ),
          backgroundNodeHealthProbeProvider.overrideWithValue(
            () async => await gate?.future ?? health,
          ),
        ],
      );
      addTearDown(c.dispose);
      final ctrl = c.read(backgroundNodeProvider.notifier);
      await ctrl.recoverOnResume(canRestart: () => true);
      expect(starts, 0);
      await ctrl.set(true);
      await ctrl.recoverOnResume(canRestart: () => false);
      expect(starts, 0);
      await ctrl.recoverOnResume(canRestart: () => true);
      expect(starts, 1);
      health = BackgroundNodeHealth.restricted;
      await ctrl.recoverOnResume(canRestart: () => true);
      expect(starts, 1);
      final pending = gate = Completer<BackgroundNodeHealth>();
      final checking = ctrl.recoverOnResume(canRestart: () => true);
      await ctrl.set(false);
      pending.complete(BackgroundNodeHealth.inactive);
      await checking;
      expect(starts, 1);
    },
  );

  test('defaults off and toggles state', () async {
    final c = ProviderContainer();
    addTearDown(c.dispose);

    expect(c.read(backgroundNodeProvider), isFalse);

    await c.read(backgroundNodeProvider.notifier).set(true);
    expect(c.read(backgroundNodeProvider), isTrue);

    await c.read(backgroundNodeProvider.notifier).set(false);
    expect(c.read(backgroundNodeProvider), isFalse);
  });

  test('applyIfNodeUp is a safe no-op off-Android', () async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    // Never throws regardless of nodeUp (VeilBackground is a no-op off-Android).
    await c.read(backgroundNodeProvider.notifier).applyIfNodeUp(nodeUp: true);
    await c.read(backgroundNodeProvider.notifier).applyIfNodeUp(nodeUp: false);
  });

  /// Turning the switch ON asks the platform to start a foreground service, and
  /// from Android 12 the platform is entitled to REFUSE — `startForeground()`
  /// throws for an app the system does not consider eligible. The write that
  /// remembers the choice used to sit after that call and outside its
  /// protection, so a refusal skipped it: the switch read ON from memory and
  /// snapped back to OFF the next time the notifier was rebuilt, with the node
  /// no longer surviving the screen going off. Seen on a real phone — ON and a
  /// running service at 04:28, OFF and no service at 04:59, same app process.
  group('a platform refusal must not eat the choice', () {
    // Narrower than it may read: with no node in this container `set(true)`
    // never reaches the platform call at all (the premise assertion below says
    // so out loud). What it pins is that the write happens on the ON path.
    // The ordering against a REFUSING platform is the next test.
    test('ON reaches disk', () async {
      SharedPreferences.setMockInitialValues({});
      var started = false;
      final c = ProviderContainer(
        overrides: [
          backgroundServiceProvider.overrideWithValue(
            BackgroundServiceActions(
              start: () async {
                started = true;
                throw StateError('startForeground refused');
              },
              stop: () async {},
            ),
          ),
        ],
      );
      addTearDown(c.dispose);

      await c.read(backgroundNodeProvider.notifier).set(true);

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getBool('keep_node_background'),
        isTrue,
        reason:
            'the person asked for background operation; a service that will '
            'not start yet is retried on the next node boot, but a choice that '
            'was never written is gone',
      );
      expect(c.read(backgroundNodeProvider), isTrue);
      expect(
        started,
        isFalse,
        reason:
            'premise: no node in this container, so start() is not attempted — '
            'this test is about the write, not about a refusal',
      );
    });

    test('the write happens before the platform call is attempted', () async {
      SharedPreferences.setMockInitialValues({});
      String? persistedWhenCalled;
      final c = ProviderContainer(
        overrides: [
          backgroundServiceProvider.overrideWithValue(
            BackgroundServiceActions(
              start: () async {},
              stop: () async {
                final prefs = await SharedPreferences.getInstance();
                persistedWhenCalled = prefs
                    .getBool('keep_node_background')
                    ?.toString();
                throw StateError('platform refused');
              },
            ),
          ),
        ],
      );
      addTearDown(c.dispose);

      // set(false) always reaches the platform call, node up or not.
      await expectLater(
        c.read(backgroundNodeProvider.notifier).set(false),
        throwsStateError,
      );
      expect(
        persistedWhenCalled,
        'false',
        reason:
            'the choice must already be on disk by the time the platform is '
            'asked, so a refusal cannot take it with it',
      );
    });
  });
}
