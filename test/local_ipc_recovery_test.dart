import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/state/local_ipc_recovery.dart';

void main() {
  test('replacement cooldown measures the actual elapsed interval', () {
    var elapsed = Duration.zero;
    final cooldown = LocalIpcRecoveryCooldown(elapsed: () => elapsed);
    expect(cooldown.tryBegin(), isTrue);
    elapsed = const Duration(minutes: 1, seconds: 59);
    expect(cooldown.tryBegin(), isFalse);
    elapsed = const Duration(minutes: 2);
    expect(cooldown.tryBegin(), isTrue);
    expect(cooldown.tryBegin(), isFalse);
    elapsed = const Duration(minutes: 4);
    expect(cooldown.tryBegin(), isTrue);
  });

  test('a terminal essential lane needs recovery', () {
    for (final lane in [
      LocalIpcLane.chat,
      LocalIpcLane.realtime,
      LocalIpcLane.mailbox,
      LocalIpcLane.sibling,
      LocalIpcLane.files,
    ]) {
      expect(hasRecoverableLocalIpcFailure({lane: 7}), isTrue);
      expect(hasRecoverableLocalIpcFailure({lane: null}), isTrue);
    }
  });

  test('a capacity limit or optional lane does not restart the stack', () {
    expect(hasRecoverableLocalIpcFailure({}), isFalse);
    expect(hasRecoverableLocalIpcFailure({LocalIpcLane.files: 9}), isFalse);
    expect(
      hasRecoverableLocalIpcFailure({
        LocalIpcLane.media: 7,
        LocalIpcLane.capability: 8,
      }),
      isFalse,
    );
    expect(
      hasRecoverableLocalIpcFailure({
        LocalIpcLane.files: 9,
        LocalIpcLane.chat: 8,
      }),
      isTrue,
    );
  });
}
