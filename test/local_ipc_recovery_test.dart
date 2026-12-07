import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/state/local_ipc_recovery.dart';

void main() {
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
