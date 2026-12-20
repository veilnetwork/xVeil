import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/domain/sovereign_recovery.dart';
import 'package:xveil/features/onboarding/certificate_restore_input.dart';
import 'package:xveil/features/onboarding/recovery_certificate_step.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/l10n/app_localizations_en.dart';

void main() {
  testWidgets(
    'custom recovery code protects the same identity across cancelled exports',
    (tester) async {
      final l = AppL10nEn();
      final original = mintSovereignIdentity();
      const code = ' Свой длинный код 42 ';
      final exports = <String>[];
      MintedRecovery? active;
      Uint8List? kept;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: Scaffold(
            body: RecoveryCertificateStep(
              mintFresh: () => original,
              onMinted: (value) => active = value,
              save: (certificate, _) async {
                exports.add(certificate);
                return exports.length > 1;
              },
              onDone: ({required bool saved, Uint8List? credential}) =>
                  kept = credential,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String label) async {
        final target = find.text(label);
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap(l.onboardCodeCustom);
      expect(find.text(original.code), findsNothing);
      final fields = find.byType(TextField);
      await tester.enterText(fields.first, code);
      await tester.enterText(fields.last, 'wrong');
      await tester.pump();
      expect(find.text(l.onboardCodeMismatch), findsOneWidget);
      expect(find.text(l.onboardRecoveryCertificateDetails), findsNothing);
      await tester.enterText(fields.last, code);
      await tester.pump();
      final folder = defaultTargetPlatform == TargetPlatform.macOS;
      final save = folder
          ? l.devicesSaveCertificateInFolder
          : l.devicesSaveCertificate;
      await tap(save);
      expect(exports, hasLength(1));
      expect(kept, isNull);
      if (folder) {
        expect(tester.widget<TextField>(fields.first).controller!.text, code);
        expect(tester.widget<TextField>(fields.last).controller!.text, code);
      } else {
        await tap(l.onboardCodeRandom);
        expect(find.text(active!.code), findsOneWidget);
        await tap(l.onboardCodeCustom);
        await tester.enterText(fields.first, code);
        await tester.enterText(fields.last, code);
        await tester.pump();
      }
      await tap(save);
      if (folder) expect(exports.last, exports.first);
      await tap(l.onboardCertContinue);
      expect(exports, hasLength(2));
      final certificate = SovereignRecoveryCertificate.parse(exports.last);
      expect(certificate.nodeId, original.nodeId);
      expect(certificate.bytes, kept);
      expect(active!.code, code);
      expect(await nativeRecoveryCodeOpens(certificate.bytes, code), isTrue);
      expect(
        await nativeRecoveryCodeOpens(certificate.bytes, original.code),
        isFalse,
      );
      expect(
        await nativeRecoveryCodeOpens(original.credential, original.code),
        isTrue,
      );
    },
    variant: TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.android,
    }),
    skip: Platform.environment['VEIL_FFI_DYLIB']?.isNotEmpty != true,
  );
}
