import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/features/settings/battery_warning.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/battery_power.dart';
import 'package:xveil/state/call_slot.dart';
import 'package:xveil/state/nickname_controller.dart';
import 'package:xveil/state/providers.dart';

class _Controller extends AppController {
  bool enabled = true;
  @override
  AppState build() => const AppState(AppPhase.ready);
  @override
  bool get activeLazyMining => enabled;
  @override
  Future<bool> setSingleLazyMining(bool enabled) async {
    this.enabled = enabled;
    ref.read(miningRevisionProvider.notifier).state++;
    return true;
  }
}

void main() {
  test('Linux ignores battery peripherals and charging batteries', () async {
    final root = await Directory.systemTemp.createTemp('battery-test');
    addTearDown(() => root.delete(recursive: true));
    for (final name in ['mouse', 'internal']) {
      final dir = await Directory('${root.path}/$name').create();
      await File('${dir.path}/type').writeAsString('Battery\n');
      await File(
        '${dir.path}/status',
      ).writeAsString(name == 'mouse' ? 'Discharging' : 'Charging');
    }
    await File('${root.path}/mouse/scope').writeAsString('Device');
    expect(await linuxBattery(root), false);
    await File('${root.path}/internal/status').writeAsString('Discharging\n');
    expect(await linuxBattery(root), true);
  });
  testWidgets('warn on battery, keep calls, optimize only after consent', (
    tester,
  ) async {
    final power = StreamController<bool>.broadcast();
    final ctrl = _Controller();
    final c = ProviderContainer(
      overrides: [
        appControllerProvider.overrideWith(() => ctrl),
        batteryPowerProvider.overrideWith((ref) => power.stream),
      ],
    );
    addTearDown(c.dispose);
    addTearDown(power.close);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: Scaffold(body: BatteryWarning()),
        ),
      ),
    );
    final icon = find.byIcon(Icons.warning_amber_rounded);
    power.add(false);
    await tester.pumpAndSettle();
    expect(icon, findsNothing);
    power.add(true);
    await tester.pumpAndSettle();
    expect(icon, findsOneWidget);
    var cancelled = false;
    c.read(nicknameMiningProvider.notifier).state = () => cancelled = true;
    await tester.pumpAndSettle();
    final l = AppL10n.of(tester.element(find.byType(BatteryWarning)));
    Future<void> act(String label) async {
      await tester.tap(icon);
      await tester.pumpAndSettle();
      expect(find.textContaining(l.batteryNickname), findsOneWidget);
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await act(l.actionCancel);
    expect(ctrl.enabled, true);
    expect(cancelled, false);
    final slot = c.read(callSlotProvider);
    final lease = slot.acquire(CallSlotOwner.direct)!;
    await act(l.batteryOptimize);
    expect(find.text(l.batteryWaitForCall), findsOneWidget);
    expect(ctrl.enabled, true);
    slot.release(lease);
    await act(l.batteryOptimize);
    expect(ctrl.enabled, false);
    expect(cancelled, true);
    c.read(nicknameMiningProvider.notifier).state = null;
    await tester.pumpAndSettle();
    expect(icon, findsNothing);
  });
}
