// The descriptor ceiling is a capacity limit, so it must be raised where every
// host reaches it, and read back honestly.
//
// The probe that motivated this (test/native/boot_budget_probe.dart) failed on
// the THIRD identity under a 256 ceiling and passed at 512/1024/4096, so these
// assertions are about the mechanism that decides that outcome.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/descriptor_budget.dart';

void main() {
  test('the resource id is per-platform, not a shared constant', () {
    // Darwin sys/resource.h: RLIMIT_NOFILE 8.
    expect(rlimitNoFileFor(isDarwin: true), 8);
    // Linux/Android asm-generic/resource.h: RLIMIT_NOFILE 7, and 8 there is
    // RLIMIT_MEMLOCK — raising that instead would fix nothing.
    expect(rlimitNoFileFor(isDarwin: false), 7);
    expect(rlimitNoFileFor(isDarwin: false), isNot(8));
  });

  test('the ceiling can be read', () {
    if (Platform.isWindows) {
      expect(currentDescriptorLimit(), isNull);
      return;
    }
    final limit = currentDescriptorLimit();
    expect(limit, isNotNull);
    expect(limit, greaterThan(0));
  });

  test('raising it reaches at least 512, the measured three-identity floor', () {
    if (Platform.isWindows) {
      expect(raiseDescriptorLimitForNodes(), isNull);
      return;
    }
    final raised = raiseDescriptorLimitForNodes();
    expect(raised, isNotNull);
    // 512 was the smallest ceiling at which three identities booted; anything
    // below it leaves the reported failure in place.
    expect(raised, greaterThanOrEqualTo(512));
    expect(currentDescriptorLimit(), raised);
  });

  test('raising twice is idempotent and never lowers the ceiling', () {
    if (Platform.isWindows) return;
    final first = raiseDescriptorLimitForNodes();
    final second = raiseDescriptorLimitForNodes();
    expect(second, first);
    expect(second, greaterThanOrEqualTo(first!));
  });
}
