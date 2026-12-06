import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/diagnostic_background.dart';
import 'package:xveil/core/diagnostic_journal.dart';

class _Private {
  @override
  String toString() => throw StateError('private object must stay unread');
}

class _WorkTimer implements Stopwatch {
  _WorkTimer(this.elapsedMicroseconds);
  @override
  final int elapsedMicroseconds;
  @override
  void stop() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('file diagnostics separate stream kinds and completed work times', () {
    fakeAsync((clock) {
      final journal = DiagnosticJournal(enabled: true);
      final activity = DiagnosticFileActivity(
        journal: journal,
        interval: const Duration(seconds: 1),
      );
      activity.sent(40, streamKind: FileStreamKind.anonymous);
      activity.sent(60, streamKind: FileStreamKind.session);
      activity.sent(20);
      activity.finishWork(FileTransferWork.sourceRead, _WorkTimer(320));
      activity.finishWork(FileTransferWork.sourceRead, _WorkTimer(180));
      activity.finishWork(FileTransferWork.transportWrite, _WorkTimer(700));
      activity.finishWork(FileTransferWork.destinationWrite, _WorkTimer(800));
      clock.elapse(const Duration(seconds: 1));
      List<dynamic> samples() => (journal.toJson()['events'] as List)
          .where((e) => e['event'] == 'fileTransferSample')
          .toList();
      expect(samples().single['values'], containsPair('fileTxBytes', 120));
      expect(
        samples().single['values'],
        containsPair('fileTxAnonymousBytes', 40),
      );
      expect(
        samples().single['values'],
        containsPair('fileTxSessionBytes', 60),
      );
      expect(samples().single['values'], containsPair('fileSourceReadUs', 500));
      expect(
        samples().single['values'],
        containsPair('fileTransportWriteUs', 700),
      );
      expect(
        samples().single['values'],
        containsPair('fileDestinationWriteUs', 800),
      );
      clock.elapse(const Duration(seconds: 1));
      expect(samples().last['values'], containsPair('fileSourceReadUs', 0));
      expect(samples().last['values'], containsPair('fileTxSessionBytes', 0));
      activity.dispose();
      final disabled = DiagnosticFileActivity(
        journal: DiagnosticJournal(enabled: false),
      );
      expect(disabled.startWork(), isNull);
      disabled.dispose();
    });
  });

  test(
    'file diagnostics count actual reads and credit waits, including failures',
    () {
      fakeAsync((clock) {
        final journal = DiagnosticJournal(enabled: true);
        final activity = DiagnosticFileActivity(
          journal: journal,
          interval: const Duration(seconds: 1),
        );
        final data = Uint8List(2048);
        Object? failure;
        Uint8List? returned;
        activity
            .measureTransportRead(() async => data)
            .then((bytes) => returned = bytes);
        activity
            .measureTransportRead(() async => throw StateError('read failed'))
            .then<void>(
              (_) => fail('expected failure'),
              onError: (Object e) => failure = e,
            );
        clock.flushMicrotasks();
        expect(returned, same(data));
        expect(failure, isA<StateError>());
        activity.recordCreditWait(const Duration(microseconds: 450));
        activity.recordCreditWait(const Duration(microseconds: 800));
        clock.elapse(const Duration(seconds: 1));
        List<dynamic> samples() => (journal.toJson()['events'] as List)
            .where((e) => e['event'] == 'fileTransferSample')
            .toList();
        expect(
          samples().single['values'],
          containsPair('fileTransportReadCalls', 2),
        );
        expect(
          samples().single['values'],
          containsPair('fileTransportReadBytes', 2048),
        );
        expect(
          samples().single['values'],
          containsPair('fileCreditWaitCalls', 2),
        );
        expect(
          samples().single['values'],
          containsPair('fileCreditWaitUs', 1250),
        );
        final late = Completer<Uint8List>();
        activity.measureTransportRead(() => late.future).ignore();
        activity.dispose();
        late.complete(data);
        clock.flushMicrotasks();
        expect(samples(), hasLength(1));
        expect(clock.pendingTimers, isEmpty);
        final disabled = DiagnosticFileActivity(
          journal: DiagnosticJournal(enabled: false),
        );
        final original = Future.value(data);
        expect(disabled.measureTransportRead(() => original), same(original));
        disabled.dispose();
      });
    },
  );

  test(
    'an active but completely stalled transfer keeps diagnostic sampling',
    () {
      fakeAsync((clock) {
        final journal = DiagnosticJournal(enabled: true);
        final activity = DiagnosticFileActivity(
          journal: journal,
          interval: const Duration(seconds: 1),
        );
        activity.enter();
        clock.elapse(const Duration(seconds: 10));
        final samples = (journal.toJson()['events'] as List)
            .where((e) => e['event'] == 'fileTransferSample')
            .toList();
        expect(samples, hasLength(10));
        expect(samples.last['values'], containsPair('activeFileTransfers', 1));
        activity.leave();
        clock.elapse(const Duration(seconds: 4));
        final after = (journal.toJson()['events'] as List)
            .where((e) => e['event'] == 'fileTransferSample')
            .toList();
        expect(after.length, 11);
        activity.dispose();
      });
    },
  );

  test(
    'file diagnostics aggregate payload and stop sampling after quiet tail',
    () {
      fakeAsync((clock) {
        final journal = DiagnosticJournal(enabled: true);
        final activity = DiagnosticFileActivity(
          journal: journal,
          interval: const Duration(seconds: 1),
        );
        activity.sent(30);
        activity.sent(70);
        activity.received(80);
        clock.elapse(const Duration(seconds: 1));
        List<dynamic> samples() => (journal.toJson()['events'] as List)
            .where((e) => e['event'] == 'fileTransferSample')
            .toList();
        expect(samples().single['values'], containsPair('fileTxBytes', 100));
        expect(samples().single['values'], containsPair('fileRxBytes', 80));
        clock.elapse(const Duration(seconds: 3));
        expect(samples(), hasLength(4));
        clock.elapse(const Duration(seconds: 10));
        expect(samples(), hasLength(4));
        activity.dispose();
      });
    },
  );

  test('network snapshot exports only boolean flags and bounded policy', () {
    final journal = DiagnosticJournal(enabled: true);
    journal.recordBackgroundState({
      'networkSnapshotAvailable': true,
      'networkPresent': true,
      'networkCapabilitiesAvailable': true,
      'networkMetered': true,
      'processNetworkBound': false,
      'processNetworkIsDefault': _Private(),
      'networkWifi': false,
      'networkCellular': true,
      'networkVpn': false,
      'networkInternet': true,
      'networkValidated': true,
      'networkNotSuspended': true,
      'restrictBackgroundStatus': 3,
      'networkHandle': 314159265,
      'uid': 314159265,
      'ssid': 'private-canary',
      'interface': _Private(),
      'addresses': ['192.0.2.1'],
    });
    final row = (journal.toJson()['events'] as List).single as Map;
    expect(row['values'], {
      'supported': 1,
      'success': 1,
      'networkSnapshotAvailable': 1,
      'networkPresent': 1,
      'networkCapabilitiesAvailable': 1,
      'networkMetered': 1,
      'processNetworkBound': 0,
      'networkWifi': 0,
      'networkCellular': 1,
      'networkVpn': 0,
      'networkInternet': 1,
      'networkValidated': 1,
      'networkNotSuspended': 1,
      'restrictBackgroundStatus': 3,
    });
    final json = jsonEncode(journal.toJson());
    for (final private in ['private-canary', '314159265', '192.0.2.1']) {
      expect(json, isNot(contains(private)));
    }
    for (final value in <Object?>[0, 4, -1, 314159265, 2.5, '2', _Private()]) {
      journal.clear();
      journal.recordBackgroundState({
        'restrictBackgroundStatus': value,
        'networkPresent': value,
      });
      final invalid = (journal.toJson()['events'] as List).single as Map;
      expect(invalid['values'], {'supported': 1, 'success': 1});
    }
    for (final policy in [1, 2, 3]) {
      journal.clear();
      journal.recordBackgroundState({'restrictBackgroundStatus': policy});
      final valid = (journal.toJson()['events'] as List).single as Map;
      expect(valid['values'], containsPair('restrictBackgroundStatus', policy));
    }
  });

  test('handover sampling coalesces and retains native slot after timeout', () {
    fakeAsync((clock) {
      final journal = DiagnosticJournal(enabled: true);
      final gate = Completer<Map<Object?, Object?>?>();
      var reads = 0;
      final sampler = DiagnosticBackgroundSampler(
        journal: journal,
        readState: () {
          reads++;
          return reads == 1 ? gate.future : Future.value({'networkVpn': false});
        },
      );
      sampler.request();
      for (var n = 0; n < 50; n++) {
        sampler.request();
      }
      clock.flushMicrotasks();
      expect(reads, 1);
      clock.elapse(const Duration(seconds: 1));
      final timedOut = (journal.toJson()['events'] as List).single as Map;
      expect(timedOut['values'], {'success': 0});
      sampler.request();
      clock.elapse(const Duration(minutes: 1));
      expect(reads, 1, reason: 'timed-out native read still owns the slot');
      gate.complete({'networkWifi': true});
      clock.flushMicrotasks();
      expect(
        reads,
        2,
        reason: 'one coalesced follow-up observes current state',
      );
      final events = journal.toJson()['events'] as List;
      expect(events, hasLength(2));
      expect((events.last as Map)['values'], {
        'supported': 1,
        'success': 1,
        'networkVpn': 0,
      });
      sampler.dispose();
      sampler.request();
      clock.flushMicrotasks();
      expect(reads, 2);
      expect(clock.pendingTimers, isEmpty);
    });
  });

  test('disabled and disposed samplers do not start queued OS reads', () {
    fakeAsync((clock) {
      var reads = 0;
      final disabled = DiagnosticBackgroundSampler(
        journal: DiagnosticJournal(enabled: false),
        readState: () async {
          reads++;
          return null;
        },
      );
      disabled.request();
      clock.flushMicrotasks();
      expect(reads, 0);
      final gate = Completer<Map<Object?, Object?>?>();
      final enabled = DiagnosticBackgroundSampler(
        journal: DiagnosticJournal(enabled: true),
        readState: () {
          reads++;
          return gate.future;
        },
      );
      enabled.request();
      enabled.request();
      enabled.dispose();
      gate.completeError(StateError('private-canary'));
      clock.flushMicrotasks();
      expect(reads, 1);
      expect(clock.pendingTimers, isEmpty);
    });
  });

  test('malformed volume cannot smuggle identifiers into the report', () {
    for (final value in <Object?>[
      -1,
      101,
      1793000000000,
      60.5,
      'private-canary',
      _Private(),
    ]) {
      final journal = DiagnosticJournal(enabled: true);
      journal.recordBackgroundState({'callVolumePercent': value});
      final row = (journal.toJson()['events'] as List).single as Map;
      expect(row['values'], {'supported': 1, 'success': 1});
    }
  });
  test('disabled reports never probe the OS', () async {
    final journal = DiagnosticJournal(enabled: false);
    await sampleDiagnosticBackgroundState(
      journal: journal,
      readState: () async => throw StateError('must not reach the channel'),
    );
    expect(journal.toJson()['events'], isEmpty);
    expect(journal.toJson()['counts'], isEmpty);
  });

  test(
    'entrypoint reader is used without a Flutter dependency in the sampler',
    () async {
      final previous = diagnosticBackgroundReader;
      var calls = 0;
      diagnosticBackgroundReader = () async {
        calls++;
        return {'serviceForeground': true};
      };
      try {
        final journal = DiagnosticJournal(enabled: true);
        await sampleDiagnosticBackgroundState(journal: journal);
        expect(calls, 1);
        final row = (journal.toJson()['events'] as List).single as Map;
        expect(row['values'], containsPair('serviceForeground', 1));
      } finally {
        diagnosticBackgroundReader = previous;
      }
    },
  );

  test('OS export is a boolean allowlist and survives busy traffic', () async {
    final journal = DiagnosticJournal(enabled: true, capacity: 1);
    await sampleDiagnosticBackgroundState(
      journal: journal,
      readState: () async => {
        'serviceForeground': true,
        'wakeLockHeld': false,
        'interactive': true,
        'deviceIdle': false,
        'batteryExempt': true,
        'backgroundRestricted': false,
        'powerSave': _Private(),
        'hostname': 'private-canary',
        'notification': _Private(),
        'uid': 123456789,
        'systemMicMuted': false,
        'callVolumePercent': 60,
      },
    );
    journal.record(DiagnosticEvent.transportReceived);
    final retained = journal.toJson()['last_evidence'] as Map;
    final row = retained['backgroundSnapshot'] as Map;
    expect(row['values'], {
      'supported': 1,
      'success': 1,
      'serviceForeground': 1,
      'wakeLockHeld': 0,
      'interactive': 1,
      'deviceIdle': 0,
      'batteryExempt': 1,
      'backgroundRestricted': 0,
      'systemMicMuted': 0,
      'callVolumePercent': 60,
    });
    final json = jsonEncode(journal.toJson());
    expect(json, isNot(contains('private')));
    expect(json, isNot(contains('123456789')));
    (row['values'] as Map)['wakeLockHeld'] = 1;
    expect(
      ((journal.toJson()['last_evidence'] as Map)['backgroundSnapshot']
          as Map)['values'],
      containsPair('wakeLockHeld', 0),
    );
    journal.clear();
    expect(journal.toJson()['last_evidence'], isEmpty);
  });

  test(
    'unsupported and refused probes stay distinct without exception text',
    () async {
      final journal = DiagnosticJournal(enabled: true);
      await sampleDiagnosticBackgroundState(
        journal: journal,
        readState: () async => null,
      );
      await sampleDiagnosticBackgroundState(
        journal: journal,
        readState: () async => throw PlatformException(
          code: 'private-canary',
          message: '/Users/secret',
        ),
      );
      final events = journal.toJson()['events'] as List;
      expect((events.first as Map)['values'], {'supported': 0, 'success': 1});
      expect((events.last as Map)['values'], {'success': 0});
      expect(jsonEncode(journal.toJson()), isNot(contains('private-canary')));
      expect(jsonEncode(journal.toJson()), isNot(contains('/Users')));
    },
  );
}
