import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/domain/sovereign_recovery.dart';
import 'package:xveil/features/settings/recovery_protection_picker.dart';

void main() {
  test(
    'safe default, exact password confirmation and explicit bearer consent',
    () {
      expect(
        validRecoveryProtection(RecoveryProtection.code, '', '', false),
        isTrue,
      );
      expect(
        validRecoveryProtection(RecoveryProtection.fileOnly, '', '', false),
        isFalse,
      );
      expect(
        validRecoveryProtection(RecoveryProtection.fileOnly, '', '', true),
        isTrue,
      );
      expect(
        validRecoveryProtection(
          RecoveryProtection.password,
          'short',
          'short',
          true,
        ),
        isFalse,
      );
      expect(
        validRecoveryProtection(
          RecoveryProtection.password,
          'Long password!',
          'Long Password!',
          true,
        ),
        isFalse,
      );
      expect(
        validRecoveryProtection(
          RecoveryProtection.password,
          'Long password!',
          'Long password!',
          false,
        ),
        isTrue,
      );
      expect(
        validRecoveryProtection(
          RecoveryProtection.password,
          'a' * 257,
          'a' * 257,
          false,
        ),
        isFalse,
      );
    },
  );
}
