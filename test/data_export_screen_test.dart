import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:file_picker/src/platform/file_picker_method_channel.dart';
import 'package:file_picker/src/platform/file_picker_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/document_export.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/loopback_transport.dart';
import 'package:xveil/domain/identity.dart';
import 'package:xveil/domain/data_transfer.dart';
import 'package:xveil/domain/device_sync.dart';
import 'package:xveil/features/settings/data_transfer_screen.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/l10n/app_localizations_en.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/cloud_capability_service.dart';
import 'package:xveil/state/cloud_service.dart';
import 'package:xveil/state/device_sync_appliers.dart';
import 'package:xveil/state/group_service_providers.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/providers.dart';

class _App extends AppController {
  bool ours = true;
  @override
  AppState build() => AppState(
    AppPhase.ready,
    identity: Identity(nodeId: NodeId(Uint8List(32))),
  );
  @override
  bool holdsIdentity(IdentityLease lease) => ours && super.holdsIdentity(lease);
}

class _Document implements ExportDocument {
  int writes = 0, aborts = 0;
  final bytes = <int>[];
  final finishing = Completer<void>(), release = Completer<void>();
  @override
  Future<void> write(List<int> bytes) async {
    writes++;
    this.bytes.addAll(bytes);
  }

  @override
  Future<void> finish() async {
    finishing.complete();
    await release.future;
  }

  @override
  Future<void> abort() async {
    aborts++;
  }
}

void main() {
  final l = AppL10nEn();
  late ProviderContainer container;
  late _App app;
  late MessagingService messaging;

  Future<void> mount(
    WidgetTester tester,
    ExportDocumentPicker pick, {
    NodeId? deviceId,
  }) async {
    final storage = HiddenVolumeStorage.fromStore(FakeKvLogStore());
    app = _App();
    messaging = MessagingService(
      LoopbackTransport(localNodeId: deviceId ?? NodeId(Uint8List(32))),
      storage,
    );
    container = ProviderContainer(
      overrides: [
        storageProvider.overrideWithValue(storage),
        appControllerProvider.overrideWith(() => app),
        messagingServiceProvider.overrideWithValue(messaging),
        groupServiceProvider.overrideWithValue(null),
        cloudServiceProvider.overrideWithValue(null),
        cloudCapabilityServiceProvider.overrideWithValue(null),
        exportDocumentPickerProvider.overrideWithValue(pick),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: const DataTransferScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(l.transferExportOpen));
  }

  tearDown(() async {
    await messaging.dispose();
    container.dispose();
  });

  testWidgets(
    'archive belongs to the active identity, not its physical device',
    (tester) async {
      final document = _Document()..release.complete();
      await mount(
        tester,
        (_) async => document,
        deviceId: NodeId(Uint8List(32)..fillRange(0, 32, 7)),
      );
      await tester.tap(find.text(l.transferExportOpen));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        final reader = await DataTransferReader.open(
          Stream.value(document.bytes),
        );
        try {
          expect(reader.header.nodeIdHex, app.state.identity!.nodeId.hex);
          expect(
            reader.header.nodeIdHex,
            isNot(await messaging.savedSelfHex()),
          );
        } finally {
          await reader.close();
        }
      });
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'picker failure is caught and shown by the actual export button',
    (tester) async {
      var calls = 0;
      await mount(tester, (_) async {
        calls++;
        throw const DocumentExportException('open');
      });
      await tester.tap(find.text(l.transferExportOpen));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(tester.takeException(), isNull);
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text(l.transferExportFailed),
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'destination and finish keep export busy; success waits for provider close',
    (tester) async {
      final selected = Completer<ExportDocument?>();
      final document = _Document();
      var calls = 0;
      await mount(tester, (_) {
        calls++;
        return selected.future;
      });
      await tester.tap(find.text(l.transferExportOpen));
      await tester.pump();
      expect(calls, 1);
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, l.transferExportOpen),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, l.transferExportSealed),
            )
            .onPressed,
        isNull,
      );
      selected.complete(document);
      for (var i = 0; i < 40 && !document.finishing.isCompleted; i++) {
        await tester.pump();
      }
      expect(document.finishing.isCompleted, isTrue);
      expect(document.writes, greaterThan(0));
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.byWidgetPredicate(
            (w) => w is Text && (w.data ?? '').startsWith('Written:'),
          ),
        ),
        findsNothing,
      );
      document.release.complete();
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.byWidgetPredicate(
            (w) => w is Text && (w.data ?? '').startsWith('Written:'),
          ),
        ),
        findsOneWidget,
      );
      expect(document.aborts, 0);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'identity switch in an open picker aborts selected destination without writing',
    (tester) async {
      final selected = Completer<ExportDocument?>();
      final document = _Document();
      await mount(tester, (_) => selected.future);
      await tester.tap(find.text(l.transferExportOpen));
      await tester.pump();
      app.ours = false;
      selected.complete(document);
      await tester.pumpAndSettle();
      expect(document.writes, 0);
      expect(document.aborts, 1);
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text(l.transferIdentitySwitched),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  for (final (label, switchesIdentity) in [
    ('switching identity', true),
    ('refusing a conflicting key', false),
  ]) {
    testWidgets(
      '$label during import shows an interrupted merge with progress',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(800, 1100));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await mount(tester, (_) async => null);
        final storage = container.read(storageProvider);
        const currentKey = '[identity]\nkey = "fixture-current"';
        if (!switchesIdentity) await storage.saveNodeConfig(currentKey);
        container.read(deviceSyncAppliersProvider).register((_) {
          if (switchesIdentity) app.ours = false;
        }, settle: () async {});
        final event = DeviceSyncEvent(
          kind: DeviceSyncKind.contactUp,
          key: '1' * 64,
          tsMs: 1,
          payload: const {},
        );
        final out = BytesBuilder();
        final writer = await DataTransferWriter.open(
          sink: (bytes) async => out.add(bytes),
          header: TransferHeader(
            createdMs: 1,
            nodeIdHex: app.state.identity!.nodeId.hex,
            includesIdentity: !switchesIdentity,
            includesFiles: false,
          ),
        );
        await writer.add(
          TransferRecord(
            kind: TransferRecordKind.sync,
            meta: {'b': event.toBody()},
          ),
        );
        if (!switchesIdentity) {
          await writer.add(
            const TransferRecord(
              kind: TransferRecordKind.profile,
              meta: {'displayName': 'Saved profile'},
            ),
          );
          await writer.add(
            TransferRecord(
              kind: TransferRecordKind.identity,
              payload: utf8.encode('[identity]\nkey = "fixture-incoming"'),
            ),
          );
        }
        await writer.add(
          const TransferRecord(
            kind: TransferRecordKind.setting,
            meta: {'key': 'nickname:claimed', 'v': 'should not land'},
          ),
        );
        await writer.close();
        final bytes = out.takeBytes();
        final original = FilePickerPlatform.instance;
        final picker = MethodChannelFilePicker();
        FilePickerPlatform.instance = picker;
        final messenger = tester.binding.defaultBinaryMessenger;
        final directory = Directory.systemTemp.createTempSync('xveil_import_');
        final file = File('${directory.path}/archive.xveilbk')
          ..writeAsBytesSync(bytes);
        messenger.setMockMethodCallHandler(picker.methodChannel, (_) async {
          return [
            {
              'name': 'archive.xveilbk',
              'path': file.path,
              'size': bytes.length,
            },
          ];
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(picker.methodChannel, null);
          FilePickerPlatform.instance = original;
          directory.deleteSync(recursive: true);
        });

        Future<void> waitFor(Finder finder) async {
          for (var i = 0; i < 50 && finder.evaluate().isEmpty; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump(const Duration(milliseconds: 16));
          }
          expect(finder, findsOneWidget);
          await tester.pumpAndSettle();
        }

        await tester.tap(find.text(l.transferImportPick));
        await waitFor(find.text(l.transferImportConfirmTitle));
        await tester.tap(find.text(l.transferImportAction));
        final summary = l.transferImportInterrupted(
          switchesIdentity
              ? l.transferIdentitySwitched
              : l.transferRefusedHasIdentity,
          1,
          0,
          0,
        );
        await waitFor(
          find.text(
            switchesIdentity
                ? summary
                : '$summary\n${l.transferImportProfileSaved}',
          ),
        );
        if (!switchesIdentity) {
          expect(await storage.loadNodeConfig(), currentKey);
          expect((await storage.loadProfile())?.displayName, 'Saved profile');
        }
        expect(await storage.getSetting('nickname:claimed'), isNull);
        expect(find.text(l.transferImportDone(1, 0, 0)), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }
}
