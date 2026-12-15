import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/features/identity/add_identity_screen.dart';
import 'package:xveil/l10n/app_localizations.dart';

Widget _host() => const ProviderScope(
  child: MaterialApp(
    localizationsDelegates: AppL10n.localizationsDelegates,
    supportedLocales: AppL10n.supportedLocales,
    home: AddIdentityScreen(),
  ),
);

void main() {
  testWidgets(
    'tabs isolate passwords and require the certificate before setup',
    (tester) async {
      await tester.pumpWidget(_host());
      await tester.pump();
      final l = AppL10n.of(tester.element(find.byType(AddIdentityScreen)));
      await tester.enterText(
        find.widgetWithText(TextField, l.addIdentityNewPassword),
        'private',
      );
      await tester.tap(find.text(l.addTabExisting));
      await tester.pumpAndSettle();
      expect(find.text(l.manageBindPassword), findsOneWidget);
      expect(find.text('private'), findsNothing);
      expect(find.text(l.addIdentityNewPassword), findsNothing);
      await tester.tap(find.text(l.addTabCertificate));
      await tester.pumpAndSettle();
      expect(find.text(l.onboardRestorePickCertificate), findsOneWidget);
      expect(find.text(l.onboardRestoreCertificateBody), findsOneWidget);
      expect(find.text(l.addSpaceAttach), findsNothing);
      await tester.tap(find.text(l.addTabNew));
      await tester.pumpAndSettle();
      expect(find.text('private'), findsNothing);
    },
  );

  testWidgets('converting (single mode) asks for a name for the current '
      'identity + a master password', (tester) async {
    await tester.pumpWidget(_host());
    await tester.pump();

    // Default app state is bootstrapping → isMaster false → converting form.
    expect(find.text('Name for your current identity'), findsOneWidget);
    expect(find.text('New identity name'), findsOneWidget);
    expect(find.text('New identity password'), findsOneWidget);
    expect(find.text('Space password'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Create'),
      200,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('Create'), findsOneWidget);
  });

  testWidgets('submitting an incomplete form shows a validation message', (
    tester,
  ) async {
    await tester.pumpWidget(_host());
    await tester.pump();

    await tester.drag(find.byType(ListView), const Offset(0, -400));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create'));
    await tester.pump();
    expect(find.text('Fill in every field.'), findsOneWidget);
  });
}
