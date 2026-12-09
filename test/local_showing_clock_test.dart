import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/local_showing_clock.dart';

void main() {
  test(
    'a restored future date is anchored once, not renewed on correction',
    () {
      final clock = LocalShowingClock<String>();
      const entry = (4, 10000);
      expect(
        clock.observe('chat', [entry], wallMs: 100, elapsedMs: 500)[entry],
        500,
      );
      expect(
        clock.observe('chat', [entry], wallMs: 50000, elapsedMs: 700)[entry],
        500,
      );
    },
  );

  test(
    'compaction retains the earlier observation even if its date is later',
    () {
      final clock = LocalShowingClock<String>();
      final entries = <ShowingEntry>[(1, 3000)];
      final starts = clock.observe(
        'chat',
        entries,
        wallMs: 3000,
        elapsedMs: 1000,
      );
      LocalShowingClock.append(
        entries,
        starts,
        (2, 1000),
        elapsedMs: 1100,
        cap: 1,
      );
      expect(entries, [(2, 3000)]);
      expect(starts, {(2, 3000): 1000});
    },
  );
}
