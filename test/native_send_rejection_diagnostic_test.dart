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
    'latest local receive outcomes survive sampling on both IPC lanes',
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
      VeilEvent status(int reason, List<int> counts) {
        final data = ByteData(26)
          ..setUint8(0, 1)
          ..setUint8(1, reason);
        for (var i = 0; i < counts.length; i++) {
          data.setUint32(2 + 4 * i, counts[i]);
        }
        return event(VeilEventKind.sdkReceiveStatus, data.buffer.asUint8List());
      }

      try {
        chat.add(status(0, [0, 0, 0, 0, 0, 0]));
        chat.add(status(1, [7, 3, 1, 1, 1, 1]));
        realtime.add(status(4, [1, 1, 0, 0, 0, 0]));
        chat.add(status(9, [0, 0, 0, 0, 0, 0])); // unknown reason
        chat.add(status(0, [1, 2, 0, 0, 0, 0])); // inconsistent counts
        VeilEvent daemon(List<int> values) {
          final data = ByteData(17)..setUint8(0, 1);
          for (var i = 0; i < values.length; i++) { data.setUint32(1 + i * 4, values[i]); }
          return event(VeilEventKind.ipcDeliveryStatus, data.buffer.asUint8List());
        }
        chat.add(daemon([2, 0, 1, 1]));
        realtime.add(daemon([0, 1, 0, 0]));
        await pumpEventQueue();
        final latest = journal.toJson()['last_evidence'] as Map;
        expect(latest['nativeDaemonDeliveryStatus']['values']['daemonReliableRefused'], 1);
        expect(latest['nativeDaemonRealtimeDeliveryStatus']['values']['daemonReceiverClosed'], 1);
        expect(latest['nativeChatReceiveStatus']['values'], {
          'code': 1,
          'sdkReceived': 7,
          'sdkEnqueued': 3,
          'sdkQueueFull': 1,
          'sdkReceiverClosed': 1,
          'sdkEndpointMissing': 1,
          'sdkMalformed': 1,
        });
        expect(latest['nativeRealtimeReceiveStatus']['values']['code'], 4);
        expect(
          latest['nativeRealtimeReceiveStatus']['values']['sdkEnqueued'],
          1,
        );
      } finally {
        await retirement.close();
        await first.cancel();
        await second.cancel();
        await chat.close();
        await realtime.close();
      }
    },
  );

  test(
    'stage observations are retained once across IPC broadcast lanes',
    () async {
      final chat = StreamController<VeilEvent>.broadcast();
      final realtime = StreamController<VeilEvent>.broadcast();
      final retirement = StreamController<void>.broadcast();
      final journal = DiagnosticJournal(enabled: true, capacity: 1);
      final primary = observeNativeSendRejections(
        changes: () => chat.stream,
        retirement: retirement.stream,
        journal: journal,
      );
      final signaling = observeNativeSendRejections(
        changes: () => realtime.stream,
        retirement: retirement.stream,
        journal: journal,
        realtime: true,
      );
      addTearDown(primary.cancel);
      addTearDown(signaling.cancel);
      addTearDown(chat.close);
      addTearDown(realtime.close);
      void send(int stage, int kind, List<int> values) {
        final data = ByteData(31)
          ..setUint8(0, 1)
          ..setUint8(1, stage)
          ..setUint8(2, kind);
        for (var i = 0; i < values.length; i++) {
          data.setUint32(3 + 4 * i, values[i]);
        }
        final ev = event(
          VeilEventKind.keyDiagnosticDetail,
          data.buffer.asUint8List(),
        );
        chat.add(ev);
        realtime.add(ev);
      }

      send(1, 1, [3, 2, 0, 1, 1, 0, 0]);
      send(3, 2, [2, 1, 0]);
      send(1, 3, [1, 0]);
      send(4, 4, [3, 7, 1, 0]);
      send(3, 5, [3]);
      send(3, 5, [99]); // unknown category, never exported
      final delivery = ByteData(81)..setUint8(0, 1);
      for (var i = 0; i < 20; i++) {
        delivery.setUint32(1 + 4 * i, i + 1);
      }
      final snapshot = event(VeilEventKind.deliveryDiagnostic, delivery.buffer.asUint8List());
      chat.add(snapshot);
      realtime.add(snapshot);
      chat.add(event(VeilEventKind.deliveryDiagnostic, [1, 0])); // malformed
      final recovery = ByteData(97)..setUint8(0, 1);
      for (var i = 0; i < 24; i++) {
        recovery.setUint32(1 + 4 * i, i + 1);
      }
      final recoveryEvent = event(
        VeilEventKind.ratchetDiagnostic, recovery.buffer.asUint8List());
      chat.add(recoveryEvent);
      realtime.add(recoveryEvent);
      chat.add(event(VeilEventKind.ratchetDiagnostic, [1, 0]));


      await pumpEventQueue();
      final report = journal.toJson();
      final counts = report['counts'] as Map;
      final retained = report['last_evidence'] as Map;
      expect(counts['nativeKeyDocumentQuery'], 1);
      expect(retained['nativeKeyDocumentQuery']['values'], {
        'keyQuerySelected': 3,
        'keyQueryAdmitted': 2,
        'keyQueryValueReplies': 0,
        'keyQueryEmptyReplies': 1,
        'keyQueryTimeouts': 1,
        'keyQueryClosed': 0,
        'keyQueryRejected': 0,
      });
      expect(retained['nativeKeyCertificateSelection']['values'], {
        'keyCandidates': 2,
        'keyVerifiedCandidates': 1,
        'keyOlderCandidates': 0,
      });
      expect(retained['nativeKeyDocumentAuthorization']['values'], {
        'keyCheckpointPending': 1,
        'keyAuthorizationReady': 0,
      });
      expect(retained['nativeKeyPublication']['values'], {
        'keyPublicationSessions': 3,
        'keyPublicationLocalMask': 7,
        'keyPublicationOfferedOne': 1,
        'keyPublicationOfferedThree': 0,
      });
      expect(retained['nativeKeyCertificateRejection']['values'], {'code': 3});
      expect(counts['nativeKeyCertificateRejection'], 1);
      expect(counts['nativeDeliveryStages'], 1);
      final stages = retained['nativeDeliveryStages']['values'] as Map;
      expect(stages.length, 20);
      expect(stages['deliveryFamilyCertificates'], 1);
      expect(stages['deliveryFamilySourceAccepted'], 4);
      expect(stages['deliveryTerminalAppAccepted'], 13);
      expect(stages['deliveryEndpointMissing'], 15);
      expect(stages['deliveryTerminalAdmissionDeferred'], 20);
      expect(counts['nativeRatchetRecovery'], 1);
      final ratchet = retained['nativeRatchetRecovery']['values'] as Map;
      expect(ratchet.length, 24);
      expect(ratchet['ratchetNoSession'], 3);
      expect(ratchet['ratchetFeedbackAdmitted'], 14);
      expect(ratchet['ratchetFeedbackApplied'], 22);
      expect(ratchet['ratchetFeedbackSuppressed'], 24);


      await retirement.close();
    },
  );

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
