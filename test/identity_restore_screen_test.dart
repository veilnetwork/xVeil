// The screen that lets an identity already in this container come back from its
// certificate. Before it existed, both places describing the failure named an
// action the app did not offer: the certificate input lived only in onboarding
// and add-identity, so a person told to "restore from the certificate" had
// nowhere to do it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/features/identity/identity_restore_screen.dart';
import 'package:xveil/features/network/network_screen.dart';
import 'package:xveil/l10n/app_localizations.dart';

void main() {
  testWidgets('the restore screen offers the certificate input', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        home: IdentityRestoreScreen(),
      ),
    );
    await tester.pumpAndSettle();

    // The two things only the person can hold are asked for here, and nothing
    // is recreated: the certificate names the address, the code opens it.
    expect(find.text('Restore this identity'), findsOneWidget);
    expect(find.byType(TextField), findsWidgets);
  });

  test('the network card names a route that exists', () {
    // The card used to end with no action while its own text said to restore.
    // The route it now opens must be the one the router registers.
    expect(NetworkScreen.restoreRoute, '/identity-restore');
  });
}
