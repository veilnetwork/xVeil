import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/features/settings/devices_screen.dart';
import 'package:xveil/l10n/app_localizations.dart';

void main() {
  for (final source in [false, true]) {
    testWidgets('pairing direction at phone width, source=$source', (
      tester,
    ) async {
      var reverse = false;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 272,
                child: StatefulBuilder(
                  builder: (context, update) => DevicePairingTabs(
                    source: source,
                    reverse: reverse,
                    onChanged: (value) => update(() => reverse = value),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(DevicePairingTabs)));
      final first = source ? l.devicesPairTabShow : l.devicesPairTabScan;
      final second = source ? l.devicesPairTabScan : l.devicesPairTabShow;
      expect(
        tester.getCenter(find.text(first)).dx,
        lessThan(tester.getCenter(find.text(second)).dx),
      );
      await tester.tap(find.text(second));
      await tester.pumpAndSettle();
      expect(reverse, isTrue);
      await tester.tap(find.text(first));
      await tester.pumpAndSettle();
      expect(reverse, isFalse);
      expect(
        l.devicesPairScanHint.split('\n')[1],
        '«Мои устройства» → «Связать новое устройство».',
      );
      expect(l.devicesPairScanHint.split('\n')[2], startsWith('Отсканируйте'));
      expect(tester.takeException(), isNull);
    });
  }
}
