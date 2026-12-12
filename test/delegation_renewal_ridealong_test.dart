// The delegation is carried forward wherever the secret is already typed.
//
// The window is seven days and only the master can extend it, so a device
// nobody unlocks for a week goes quiet — and the fix for that must not be
// "ask them again in a week". Every place that already asks for the secret
// renews too, which is what makes the prompt rare rather than weekly.
//
// A source guard because the alternative is a widget test per sheet over a
// real group service; what has to hold is that no prompt is left out, and
// that is a property of the file.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final screen = File(
    'lib/features/settings/devices_screen.dart',
  ).readAsStringSync();
  final service = File('lib/state/group_service.dart').readAsStringSync();

  test('every place that opens the credential renews along with it', () {
    // A link must refresh its source before merging or issuing the target
    // document. Revocation opens its signer first. Check each ceremony
    // separately so an unrelated prompt cannot satisfy either requirement.
    final opens = 'openLocalSovereign('.allMatches(screen).toList();
    expect(opens, hasLength(2));
    final linkStart = screen.indexOf(
      'Future<void> _prepare()',
      screen.indexOf('class _SourceLinkSheetState'),
    );
    expect(linkStart, greaterThan(opens.first.start));
    expect(linkStart, lessThan(opens.last.start));
    final link = screen.substring(linkStart, opens.last.end + 'words);'.length);
    expect(
      link,
      contains(
        RegExp(
          r'await widget\.service\.renewOwnDelegationQuietly\(words\);'
          r'.*?await adoptCeremonyDocument\('
          r'.*?await RealVeilStack\.delegateDeviceIntoDocument\('
          r'.*?await widget\.service\.openLocalSovereign\(words\);',
          dotAll: true,
        ),
      ),
    );
    final revoke = screen.substring(
      opens.first.start,
      screen.indexOf(
        'await RealVeilStack.revokeDeviceFromDocument(',
        opens.first.end,
      ),
    );
    expect(revoke, startsWith('openLocalSovereign(words);'));
    expect(revoke, contains('await svc.renewOwnDelegationQuietly(words);'));
  });

  test('the ride-along never fails the operation it rides on', () {
    // Anchored on the NAME, not the signature: the return type changed once
    // already (void -> bool, so a deliberate caller can report the outcome)
    // and took this guard's anchor with it.
    final start = service.indexOf('renewOwnDelegationQuietly(String secret)');
    expect(start, isNot(-1), reason: 'the ride-along was renamed or removed');
    final open = service.indexOf('async {', start) + 'async '.length;
    var depth = 0;
    var end = service.length;
    for (var i = open; i < service.length; i++) {
      if (service[i] == '{') depth++;
      if (service[i] == '}') {
        depth--;
        if (depth == 0) {
          end = i + 1;
          break;
        }
      }
    }
    final body = service.substring(start, end);
    expect(
      body.contains('catch'),
      isTrue,
      reason:
          'this rides along with somebody else\'s operation and must never be '
          'the reason it reports a failure',
    );
    // And it must not throw its own way out either.
    expect(
      body.contains('rethrow'),
      isFalse,
      reason:
          'rethrowing would fail the operation the person actually asked '
          'for, over a renewal they did not',
    );
  });

  test('a still-fresh window is not reported as a failure', () {
    final stack = File('lib/data/veil_stack.dart').readAsStringSync();
    expect(
      stack.contains('must move the window forward'),
      isTrue,
      reason:
          'the native refusal for "already fresh" must be told apart from a '
          'real failure, or every opportunistic renewal logs an error',
    );
  });

  test('the renewal stages the device key in a directory only it can read', () {
    final stack = File('lib/data/veil_stack.dart').readAsStringSync();
    final start = stack.indexOf('static Future<bool> renewOwnDelegation(');
    expect(start, isNot(-1));
    final body = stack.substring(start, start + 3000);
    expect(
      body.contains('createPrivateStagingDirectory('),
      isTrue,
      reason:
          'what is written there is device_identity_sk.bin — this device\'s '
          'signing key — and a path built by hand gets whatever the umask says. '
          'The needle was createTemp until a Linux CI runner measured 0755 on a '
          'directory mkdtemp is specified to create 0700: the mode has to be '
          'this call\'s own, not the platform\'s',
    );
  });
}
