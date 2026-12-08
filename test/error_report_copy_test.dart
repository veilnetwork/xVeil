import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/error_journal.dart';
import 'package:xveil/core/document_export.dart';
import 'package:xveil/core/diagnostic_journal.dart';
import 'package:xveil/domain/call.dart';
import 'package:xveil/domain/call_signal.dart';
import 'package:xveil/features/settings/error_report.dart';
import 'package:xveil/l10n/app_localizations.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String? copied;
  setUp(() {
    copied = null;
    errorJournal.clear();
    diagnosticJournal.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Future<void> pumpTile(WidgetTester tester) => tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppL10n.localizationsDelegates,
      supportedLocales: AppL10n.supportedLocales,
      home: const Scaffold(body: CopyErrorReportTile(phase: 'settings')),
    ),
  );

  testWidgets('a stalled clipboard reports an unconfirmed result and remains usable', (tester) async {
    final hold = Completer<void>();
    var calls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            calls++;
            if (calls == 1) await hold.future;
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
    await pumpTile(tester);
    final l = AppL10n.of(tester.element(find.byType(CopyErrorReportTile)));
    await tester.tap(find.byType(ListTile));
    await tester.pump();
    expect(calls, 1);
    expect(find.text(l.settingsCopyErrorsDone(0)), findsNothing);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(find.text(l.clipboardCopyUnconfirmed), findsOneWidget);
    expect(tester.takeException(), isNull);
    hold.complete();
    await tester.pump();
    // A late platform acknowledgement must not publish a second success notice.
    expect(find.text(l.settingsCopyErrorsDone(0)), findsNothing);
    await tester.tap(find.byType(ListTile));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(jsonDecode(copied!)['schema'], 'xveil-error-report/1');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the tile puts a parseable report on the clipboard', (
    tester,
  ) async {
    errorJournal.record(kind: 'zone', error: 'no route to peer', atMs: 1);
    await pumpTile(tester);
    await tester.tap(find.byType(ListTile));
    await tester.pumpAndSettle();

    expect(copied, isNotNull, reason: 'nothing reached the clipboard');
    final decoded = jsonDecode(copied!) as Map<String, Object?>;
    expect(decoded['schema'], 'xveil-error-report/1');
    expect(decoded['phase'], 'settings');
    expect(decoded.containsKey('profile'), isFalse);
    expect(
      ((decoded['errors'] as List).single as Map).containsKey('at'),
      isFalse,
    );
    expect(decoded['veil'], kVeilBuildVersion);
    expect(decoded['hidden_volume'], kHiddenVolumeBuildVersion);
    if (kDiagnosticReportEnabled) {
      expect((decoded['diagnostics'] as Map)['schema'], 'xveil-diagnostics/1');
      expect((decoded['diagnostics'] as Map)['system_clock'], {
        'unix_seconds': isA<int>(),
        'utc_offset_minutes': isA<int>(),
      });
    } else {
      expect(decoded.containsKey('diagnostics'), isFalse);
    }
    expect((decoded['errors']! as List), hasLength(1));
  });

  testWidgets(
    'copied diagnostics retain the terminal cause after busy traffic',
    (tester) async {
      diagnosticJournal.record(
        DiagnosticEvent.callEnded,
        values: {
          DiagnosticMetric.endReason: CallEndReason.error.index,
          DiagnosticMetric.origin: CallEndOrigin.mediaStartFailure.index,
        },
      );
      for (var i = 0; i < 400; i++) {
        diagnosticJournal.record(DiagnosticEvent.transportReceived);
      }
      await pumpTile(tester);
      await tester.tap(find.byType(ListTile));
      await tester.pumpAndSettle();
      final report = jsonDecode(copied!) as Map;
      if (kDiagnosticReportEnabled) {
        final diagnostics = report['diagnostics'] as Map;
        expect((diagnostics['last_call_end'] as Map)['values'], {
          'endReason': CallEndReason.error.index,
          'origin': CallEndOrigin.mediaStartFailure.index,
        });
      } else {
        expect(report.containsKey('diagnostics'), isFalse);
      }
    },
  );

  testWidgets(
    'an empty journal still copies — "nothing happened" is a report',
    (tester) async {
      await pumpTile(tester);
      await tester.tap(find.byType(ListTile));
      await tester.pumpAndSettle();

      expect(copied, isNotNull);
      expect((jsonDecode(copied!) as Map)['errors'], isEmpty);
    },
  );

  testWidgets('what is copied carries no id, path or payload', (tester) async {
    // The whole point of the feature is that it is safe to paste. This is the
    // end-to-end version of that promise: not "redact() works" but "what the
    // button actually produced is clean".
    errorJournal.record(
      kind: 'platform',
      error:
          'send to 7084a345b55ef17031b793b96a9edca2cb1836151490c3a67d1ceab906f2a8a2 '
          'failed opening /Users/alice/Library/Application Support/x.store',
      stack: StackTrace.fromString(
        '#0 Foo.bar (package:xveil/state/a.dart:12:3)\n'
        '#1 main (/Users/alice/Projects/xVeil/lib/main.dart:44:5)',
      ),
      atMs: 2,
    );
    await pumpTile(tester);
    await tester.tap(find.byType(ListTile));
    await tester.pumpAndSettle();

    expect(copied, isNotNull);
    expect(copied, isNot(contains('7084a345')));
    expect(copied, isNot(contains('/Users/')));
    expect(copied, isNot(contains('alice')));
    // The exception's own words are not on the clipboard either — the deny-list
    // is a second line, not the promise (audit X-06).
    expect(copied, isNot(contains('failed opening')));
    expect(copied, isNot(contains('send to')));
    // ...while still saying enough to be worth sending.
    expect(copied, contains('package:xveil/state/a.dart'));
    expect(copied, contains('"kind": "platform"'));
    expect(copied, contains('"type": "String"'));
  });
  test('OS descriptions cannot export hostnames or kernel build paths', () {
    expect(
      anonymousOsVersion(
        'Darwin Kernel Version 25.0.0: root@private-host /Users/alice',
      ),
      '25.0.0',
    );
    expect(anonymousOsVersion('Windows 10 Pro (Build 19045)'), '10');
    expect(
      anonymousOsVersion('Windows [Version 10.0.19045.1] secret'),
      '10.0.19045.1',
    );
    expect(
      anonymousOsVersion('"Майкрософт Windows 11 Pro" 10.0 (Build 26300)'),
      '10.0.26300',
    );
    expect(
      anonymousOsVersion('"Microsoft Windows 10 Pro" 10.0 (Build 19045)'),
      '10.0.19045',
    );
    expect(anonymousOsVersion('Android 13 (SDK 33)'), '13');
    expect(anonymousOsVersion('Version 26.0 (Build 25A354)'), '26.0');
    expect(anonymousOsVersion('alice@secret 192.168.1.22'), 'unknown');
  });

  testWidgets('file export contains only the same filtered report', (
    tester,
  ) async {
    Uint8List? savedBytes;
    String? suggested;
    const channel = documentExportChannel;
    final sink = BytesBuilder(copy: false);
    var finished = false;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      switch (call.method) {
        case 'open':
          suggested = args['name'] as String?;
          return {'id': 'fixture-diagnostic-export'};
        case 'write':
          sink.add(args['bytes'] as Uint8List);
          return null;
        case 'finish':
          savedBytes = sink.toBytes();
          finished = true;
          return null;
        default:
          throw StateError('unexpected document export operation');
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    errorJournal.record(
      kind: 'onboarding',
      error: const FileSystemException(
        'private message',
        '/Users/alice/secret',
        OSError('private OS detail', 13),
      ),
      atMs: 123,
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () => saveErrorReport(context, phase: 'onboarding'),
              child: const Text('save'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('save'));
    await tester.pumpAndSettle();
    expect(suggested, 'xveil-diagnostics.json');
    expect(finished, isTrue);
    expect(savedBytes, isNotNull);
    final report = utf8.decode(savedBytes!);
    final error = ((jsonDecode(report) as Map)['errors'] as List).single as Map;
    expect(error['code'], 13);
    for (final secret in [
      'alice',
      '/Users/',
      'secret',
      'private message',
      'private OS detail',
    ]) {
      expect(report, isNot(contains(secret)));
    }
  });
  test('LAN pairing exception text never enters an anonymous report', () {
    errorJournal.clear();
    errorJournal.record(
      kind: 'pairing',
      error: StateError(
        'pairing peer unreachable: ${const SocketException("private host", address: null, port: 45731)} 192.168.51.77 private-lan-host',
      ),
      atMs: 1,
    );
    final report = buildErrorReport(phase: 'settings');
    for (final secret in [
      '192.168.51.77',
      'private-lan-host',
      '45731',
      'private host',
      'pairing peer unreachable',
    ]) {
      expect(report, isNot(contains(secret)));
    }
    expect(
      ((jsonDecode(report) as Map)['errors'] as List).single['type'],
      'StateError',
    );
  });
}
