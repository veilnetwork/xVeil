import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The app's modal route must protect both the status bar and the system
/// navigation bar. Flutter's own useSafeArea flag only handles the former
/// (and the sides). The shared entry point is exercised by render tests.
void main() {
  test('all app modal sheets go through the system inset wrapper', () {
    const wrapper = 'lib/features/common/safe_modal_sheet.dart';
    final offenders = <String>[];
    var calls = 0;
    for (final file
        in Directory('lib')
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart'))) {
      final path = file.path.replaceAll('\\', '/');
      final source = file.readAsStringSync();
      if (path == wrapper) {
        expect(source, contains('useSafeArea: true'));
        continue;
      }
      if (RegExp(r'\bshowModalBottomSheet\b').hasMatch(source)) {
        offenders.add(path);
      }
      calls += RegExp(r'\bshowAppModalBottomSheet\b').allMatches(source).length;
    }
    expect(
      calls,
      greaterThanOrEqualTo(40),
      reason: 'the scan must see real callers',
    );
    expect(
      offenders,
      isEmpty,
      reason: 'use showAppModalBottomSheet to protect both system bars',
    );
  });
}
