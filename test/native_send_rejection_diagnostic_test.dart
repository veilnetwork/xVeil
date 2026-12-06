import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:veil_flutter/veil_flutter.dart';
import 'package:xveil/core/diagnostic_journal.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';

VeilEvent event(VeilEventKind kind, List<int> bytes) => VeilEvent(
  kind: kind,
  rawKind: kind.wireByte,
  payload: Uint8List.fromList(bytes),
);

void main() {
  test(
    'native refusals retain code, not payload, and retire with transport',
    () async {
      final source = StreamController<VeilEvent>.broadcast();
      final retirement = StreamController<void>.broadcast();
      final journal = DiagnosticJournal(enabled: true, capacity: 1);
      final sub = observeNativeSendRejections(
        changes: () => source.stream,
        retirement: retirement.stream,
        journal: journal,
      );
      addTearDown(sub.cancel);
      addTearDown(source.close);
      source
        ..add(event(VeilEventKind.sendFailed, [0, 12]))
        ..add(event(VeilEventKind.sendFailed, [0, 12]))
        ..add(event(VeilEventKind.sendFailed, [0, 2]))
        ..add(event(VeilEventKind.sendFailed, List.filled(32, 99)))
        ..add(event(VeilEventKind.sessionsChanged, [0, 12]));
      await pumpEventQueue();
      journal.record(DiagnosticEvent.transportSent);
      final report = journal.toJson();
      final retained =
          (report['last_evidence'] as Map)['nativeSendRejected'] as Map;
      expect(retained['values'], {'code': 2});
      expect((report['counts'] as Map)['nativeSendRejected'], 3);
      await retirement.close();
      expect(source.hasListener, isFalse);
      source.add(event(VeilEventKind.sendFailed, [0, 3]));
      await pumpEventQueue();
      expect((journal.toJson()['counts'] as Map)['nativeSendRejected'], 3);
    },
  );
}
