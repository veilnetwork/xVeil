import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/transport/nostr_device_code.dart';
import 'package:xveil/state/nostr_chat.dart';

void main() {
  NodeId id(int n) => NodeId(Uint8List(32)..first = n);
  final owner = id(1), a = id(2), b = id(3);
  final code = NostrDeviceCode.create(owner, a, b);
  test('only the intended device pair can configure the secret', () {
    for (final invalid in [
      '',
      code.substring(1),
      '$code=',
      NostrChatCode.create(a, b),
    ]) {
      expect(
        () => NostrDeviceCode.parse(invalid, owner, a, b),
        throwsFormatException,
      );
    }
    expect(
      () => NostrDeviceCode.parse(code, id(4), a, b),
      throwsFormatException,
    );
    expect(
      () => NostrDeviceCode.parse(code, owner, id(4), b),
      throwsFormatException,
    );
    expect(
      () => NostrDeviceCode.create(owner, owner, b),
      throwsFormatException,
    );
    expect(() => NostrChatCode.parse(code, a, b), throwsFormatException);
  });

  test('direction, integrity and code rotation are enforced', () async {
    final alice = NostrDeviceCode.parse(code, owner, a, b);
    final bob = NostrDeviceCode.parse(code, owner, b, a);
    expect(alice.outgoing, orderedEquals(bob.incoming));
    expect(alice.incoming, orderedEquals(bob.outgoing));
    final data = Uint8List.fromList([1, 2, 3]);
    final sealed = await alice.seal(data);
    expect(await alice.seal(data), isNot(orderedEquals(sealed)));
    expect(await bob.open(sealed), orderedEquals(data));
    expect(await alice.open(await bob.seal(data)), orderedEquals(data));
    final rejected = throwsA(isA<SecretBoxAuthenticationError>());
    await expectLater(alice.open(sealed), rejected);
    final rotated = NostrDeviceCode.parse(
      NostrDeviceCode.create(owner, a, b),
      owner,
      b,
      a,
    );
    await expectLater(rotated.open(sealed), rejected);
    sealed.last ^= 1;
    await expectLater(bob.open(sealed), rejected);
  });
}
