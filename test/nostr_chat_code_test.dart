import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/state/nostr_chat.dart';

void main() {
  final a = NodeId(Uint8List(32)..first = 1);
  final b = NodeId(Uint8List(32)..first = 2);
  final c = NodeId(Uint8List(32)..first = 3);

  test('both contacts agree on two independent directional labels', () {
    final code = NostrChatCode.create(a, b);
    final sender = NostrChatCode.parse(code, a, b);
    final receiver = NostrChatCode.parse(code, b, a);
    expect(sender.outgoing, receiver.incoming);
    expect(sender.incoming, receiver.outgoing);
    expect(sender.outgoing, isNot(sender.incoming));
    expect(NostrChatCode.create(a, b), isNot(code));
  });

  test(
    'reject codes copied into another profile or chat and damaged codes',
    () {
      final code = NostrChatCode.create(a, b);
      for (final (me, peer) in [(a, c), (c, b), (a, a)]) {
        expect(
          () => NostrChatCode.parse(code, me, peer),
          throwsFormatException,
        );
      }
      for (final invalid in [
        '',
        code.substring(1),
        '$code.',
        code.substring(0, code.length - 1),
      ]) {
        expect(() => NostrChatCode.parse(invalid, a, b), throwsFormatException);
      }
    },
  );
}
