import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/state/nostr_chat.dart';

void main() {
  final a = NodeId(Uint8List(32)..first = 1);
  final b = NodeId(Uint8List(32)..first = 2);
  final c = NodeId(Uint8List(32)..first = 3);

  test('a successful probe cannot extend a saved certificate deadline', () {
    const start = Duration(minutes: 3);
    final window = NostrCertificateWindow(start, const Duration(hours: 2));
    expect(window.nextProbe(start), start + const Duration(hours: 1));
    expect(
      window.nextProbe(window.expires - const Duration(minutes: 9)),
      window.expires - const Duration(minutes: 5),
    );
    expect(window.current(window.expires - const Duration(seconds: 1)), isTrue);
    expect(window.current(window.expires), isFalse);
    expect(
      window.nextProbe(window.expires),
      window.expires + const Duration(seconds: 30),
    );
    expect(
      NostrCertificateWindow(start, Duration.zero).current(start),
      isFalse,
    );
  });

  test('admission advances a probe once per polling interval', () {
    const start = Duration(minutes: 3);
    const tick = Duration(seconds: 30);
    final window = NostrCertificateWindow(start, const Duration(hours: 2));
    final probe = NostrProbeSchedule(1, start, window);
    expect(probe.due(start + const Duration(seconds: 29), 2), isFalse);
    expect(probe.due(start + tick, 1), isFalse);
    expect(probe.due(start + tick, 3), isTrue);
    expect(probe.due(start + const Duration(hours: 1), 1), isTrue);
    final refreshed = NostrProbeSchedule(3, start + tick, window);
    expect(refreshed.due(start + tick * 2, 3), isFalse);
    expect(NostrProbeSchedule(3, start).due(start + tick, 3), isTrue);
  });

  test('only opt-in bypasses a relay, never a direct contact', () {
    PeerInfo peer(
      NodeId id,
      bool? relay, {
      PeerState state = PeerState.active,
    }) => PeerInfo(
      nodeId: id,
      state: state,
      direction: PeerDirection.inbound,
      transport: '',
      relayCapable: relay,
    );
    for (final relay in [true, false, null]) {
      final island = peer(c, relay);
      expect(
        nostrChatPermitted(
          b,
          [island],
          alongsideRelays: true,
          verifiedDevice: (id) => id == c,
        ),
        isFalse,
      );
      expect(
        nostrChatPermitted(
          b,
          [island],
          alongsideRelays: true,
          verifiedDevice: (_) => false,
        ),
        isTrue,
      );
      expect(
        nostrChatPermitted(b, [island], alongsideRelays: false),
        relay == false,
      );
      expect(nostrChatPermitted(b, [island], alongsideRelays: true), isTrue);
      for (final enabled in [true, false]) {
        expect(
          nostrChatPermitted(b, [
            island,
            peer(b, relay),
          ], alongsideRelays: enabled),
          isFalse,
        );
        expect(
          nostrChatPermitted(b, [
            peer(b, relay, state: PeerState.closed),
          ], alongsideRelays: enabled),
          isTrue,
        );
        expect(nostrChatPermitted(b, [], alongsideRelays: enabled), isTrue);
      }
    }
  });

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
