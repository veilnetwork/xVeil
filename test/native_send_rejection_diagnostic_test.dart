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
    'chat and signaling IPC refusals remain distinct and both retire',
    () async {
      final chat = StreamController<VeilEvent>.broadcast();
      final realtime = StreamController<VeilEvent>.broadcast();
      final retirement = StreamController<void>.broadcast();
      final journal = DiagnosticJournal(enabled: true, capacity: 1);
      final first = observeNativeSendRejections(
        changes: () => chat.stream,
        retirement: retirement.stream,
        journal: journal,
      );
      final second = observeNativeSendRejections(
        changes: () => realtime.stream,
        retirement: retirement.stream,
        journal: journal,
        realtime: true,
      );
      addTearDown(first.cancel);
      addTearDown(second.cancel);
      addTearDown(chat.close);
      addTearDown(realtime.close);
      chat.add(event(VeilEventKind.sendFailed, [0, 3]));
      realtime.add(event(VeilEventKind.sendFailed, [0, 5]));
      chat.add(
        event(VeilEventKind.keyLookupFailure, [
          1,
          3,
          1,
          0,
          0,
          0,
          7,
          ...List.filled(20, 0),
        ]),
      );
      realtime.add(
        event(VeilEventKind.keyLookupFailure, [1, 1, 0, ...List.filled(24, 0)]),
      );
      realtime.add(
        event(VeilEventKind.keyLookupFailure, [
          1,
          1,
          0,
          ...List.filled(24, 99),
        ]),
      );
      await pumpEventQueue();
      final report = journal.toJson();
      final evidence = report['last_evidence'] as Map;
      expect(evidence['nativeSendRejected']['values'], {'code': 3});
      expect(evidence['nativeRealtimeSendRejected']['values'], {'code': 5});
      expect(evidence['nativeKeyLookupFailure']['values'], {
        'code': 3,
        'keyLookupDocument': 7,
        'keyLookupRegistry': 0,
        'keyLookupCertificate': 0,
        'keyLookupExpired': 0,
        'keyLookupAuthorization': 0,
        'keyLookupNegativeCache': 0,
      });
      expect(evidence['nativeRealtimeKeyLookupFailure']['values'], {'code': 1});
      expect((report['counts'] as Map)['nativeRealtimeKeyLookupFailure'], 1);
      expect((report['counts'] as Map)['nativeSendRejected'], 1);
      expect((report['counts'] as Map)['nativeRealtimeSendRejected'], 1);
      await retirement.close();
      expect(chat.hasListener, isFalse);
      expect(realtime.hasListener, isFalse);
    },
  );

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
