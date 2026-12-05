// A person looking at themselves expects a mirror. Android mirrored a front
// lens and the desktop path did not, so one call showed the phone's owner the
// right way round and the laptop's owner reversed — reported from a laptop as
// "the self thumbnail is inverted".
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  // group_call_overlay_test.dart renders camera, screen share, restored
  // camera and remote tiles and observes their actual mirror flags. That
  // covers both values of the shared helper and the group wiring. The direct
  // overlay still needs this remaining wiring guard.
  test('the direct self view asks whether the source is a screen', () {
    final source = File(
      'lib/features/calls/call_overlay.dart',
    ).readAsStringSync();
    expect(
      source,
      matches(RegExp(r'selfViewMirrored\(\s*screenSharing:')),
      reason: 'the direct overlay must not mirror a shared screen',
    );
  });
}
