import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:xveil/core/browser_link_qr.dart';
import 'package:xveil/features/settings/browser_link_qr.dart';
import 'package:xveil/l10n/app_localizations.dart';

void main() {
  final uri = 'veil:xveil-device?v=1&doc=${'A' * 5200}';
  final frames = browserLinkFrames(uri);

  test('browser frames preserve escaped ASCII and exclude online tokens', () {
    expect(frames, hasLength(11));
    expect(frames.every((f) => f.length <= 566), isTrue);
    expect(frames.map((f) => f.split(':').skip(5).join(':')).join(), uri);
    expect(browserLinkFrames(uri.replaceFirst('v=1', 'v=2')), isEmpty);
    expect(browserLinkFrames('$uri${'X' * 30000}'), isEmpty);
    expect(browserLinkFrames('$uri\n'), isEmpty);
  });

  for (final reduced in [true, false]) {
    testWidgets('QR sequence on a narrow phone, reduced motion $reduced', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: MediaQuery(
            data: MediaQueryData(
              size: const Size(320, 568),
              disableAnimations: reduced,
            ),
            child: BrowserLinkQr(uri),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(QrImageView), findsOneWidget);
      final size = tester.getSize(find.byType(QrImageView));
      expect(size.width, size.height);
      expect(find.text('1 / 11'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(reduced ? '1 / 11' : '2 / 11'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.chevron_left));
      await tester.pump();
      expect(find.text(reduced ? '11 / 11' : '1 / 11'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(find.text(reduced ? '11 / 11' : '1 / 11'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.play_arrow));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(reduced ? '1 / 11' : '2 / 11'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    });
  }
}
