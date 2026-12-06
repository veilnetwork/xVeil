import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:file_picker/src/platform/file_picker_method_channel.dart';
import 'package:file_picker/src/platform/file_picker_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/document_export.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/domain/cloud.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/data/transport/fail_closed_transport.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/loopback_transport.dart';
import 'package:xveil/domain/content_manifest.dart';
import 'package:xveil/domain/identity.dart';
import 'package:xveil/domain/data_transfer.dart';
import 'package:xveil/domain/device_sync.dart';
import 'package:xveil/features/settings/data_transfer_screen.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/l10n/app_localizations_en.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/cloud_capability_service.dart';
import 'package:xveil/state/cloud_service.dart';
import 'package:xveil/state/data_import.dart';
import 'package:xveil/state/device_sync_appliers.dart';
import 'package:xveil/state/group_service_providers.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/providers.dart';

class _PlanFaultStorage extends HiddenVolumeStorage {
  _PlanFaultStorage() : super.fromStore(FakeKvLogStore());
  bool refuseNext = true;
  Completer<void>? gate;
  final entered = Completer<void>();

  @override
  Future<List<Conversation>> loadConversations() async {
    if (refuseNext) {
      refuseNext = false;
      if (gate case final pending?) {
        entered.complete();
        await pending.future;
      } else {
        throw StateError('fixture estimate read refusal');
      }
    }
    return super.loadConversations();
  }
}

class _App extends AppController {
  bool ours = true;
  void invalidateIdentity() {
    ours = false;
    state = state.copyWith();
  }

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
    String? offlineConfig,
    HiddenVolumeStorage? fixtureStorage,
    Future<void> Function(HiddenVolumeStorage)? prepareStorage,
    bool settle = true,
  }) async {
    final storage =
        fixtureStorage ?? HiddenVolumeStorage.fromStore(FakeKvLogStore());
    if (offlineConfig != null) await storage.saveNodeConfig(offlineConfig);
    await prepareStorage?.call(storage);
    final offline = offlineConfig == null ? null : FailClosedTransport();
    if (offline != null) addTearDown(offline.dispose);
    app = _App();
    messaging = MessagingService(
      LoopbackTransport(localNodeId: deviceId ?? NodeId(Uint8List(32))),
      storage,
    );
    container = ProviderContainer(
      overrides: [
        storageProvider.overrideWithValue(storage),
        if (offline != null) veilTransportProvider.overrideWithValue(offline),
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
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
    }
    await tester.ensureVisible(find.text(l.transferExportOpen));
  }

  tearDown(() async {
    await messaging.dispose();
    container.dispose();
  });

  Future<void> mountImport(
    WidgetTester tester,
    Future<Object?> Function(MethodCall) pick, {
    ExportDocumentPicker? export,
  }) async {
    await tester.binding.setSurfaceSize(const Size(800, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await mount(tester, export ?? (_) async => null);
    final original = FilePickerPlatform.instance;
    final picker = MethodChannelFilePicker();
    FilePickerPlatform.instance = picker;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(picker.methodChannel, pick);
    addTearDown(() {
      messenger.setMockMethodCallHandler(picker.methodChannel, null);
      FilePickerPlatform.instance = original;
    });
  }

  Future<void> waitForText(WidgetTester tester, String text) async {
    final finder = find.text(text);
    for (var i = 0; i < 50 && finder.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(finder, findsOneWidget);
    await tester.pumpAndSettle();
  }

  List<Map<String, Object>> pickedArchive(File file) => [
    {'name': 'archive.xveilbk', 'path': file.path, 'size': file.lengthSync()},
  ];

  testWidgets(
    'import reads the archive held open since the confirmation preview',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync('xveil_import_');
      addTearDown(() => directory.deleteSync(recursive: true));
      final selected = File('${directory.path}/archive.xveilbk');
      await mountImport(tester, (_) async => pickedArchive(selected));
      container
          .read(deviceSyncAppliersProvider)
          .register((_) {}, settle: () async {});
      final storage = container.read(storageProvider);
      Future<void> writeArchive(
        File destination,
        String value,
        int bytes,
      ) async {
        final out = BytesBuilder();
        final writer = await DataTransferWriter.open(
          sink: (bytes) async => out.add(bytes),
          header: TransferHeader(
            createdMs: 1,
            nodeIdHex: app.state.identity!.nodeId.hex,
            includesIdentity: false,
            includesFiles: bytes > 0,
          ),
        );
        if (bytes > 0) {
          await writer.add(
            TransferRecord(
              kind: TransferRecordKind.file,
              meta: const {'id': 'preview-fixture'},
              payload: Uint8List(bytes),
            ),
          );
        }
        await writer.add(
          TransferRecord(
            kind: TransferRecordKind.setting,
            meta: {'key': 'nickname:claimed', 'v': value},
          ),
        );
        await writer.close();
        destination.writeAsBytesSync(out.takeBytes());
      }

      const attachmentSize = 256 * 1024;
      await writeArchive(selected, 'original', attachmentSize);
      await tester.tap(find.text(l.transferImportPick));
      await waitForText(tester, l.transferImportConfirmTitle);
      selected.renameSync('${directory.path}/original.xveilbk');
      await writeArchive(selected, 'replacement', 0);
      await tester.tap(find.text(l.transferImportAction));
      await waitForText(tester, l.transferImportDone(0, 1, 1));
      expect(await storage.getSetting('nickname:claimed'), 'original');
      expect(
        (await storage.loadFile('preview-fixture'))?.length,
        attachmentSize,
      );
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'import picker owns the transfer screen and an error allows retry',
    (tester) async {
      final pending = Completer<Object?>();
      var importCalls = 0, exportCalls = 0;
      await mountImport(
        tester,
        (_) => ++importCalls == 1 ? pending.future : Future.value(),
        export: (_) async {
          exportCalls++;
          return null;
        },
      );
      final importButton = find.text(l.transferImportPick);
      final exportButton = find.text(l.transferExportOpen);
      await tester.tap(importButton);
      await tester.pump();
      expect(importCalls, 1);
      for (final button in [importButton, exportButton]) {
        expect(
          tester
              .widget<OutlinedButton>(
                find.ancestor(
                  of: button,
                  matching: find.byType(OutlinedButton),
                ),
              )
              .onPressed,
          isNull,
        );
      }
      pending.completeError(PlatformException(code: 'fixture_picker_failure'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining(l.transferArchivePickFailed), findsOneWidget);
      await tester.tap(importButton);
      await tester.pumpAndSettle();
      expect(importCalls, 2);
      expect(exportCalls, 0);
      await tester.tap(exportButton);
      await tester.pumpAndSettle();
      expect(exportCalls, 1);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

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
    'offline export uses persisted identity rather than placeholder transport',
    (tester) async {
      final document = _Document()..release.complete();
      const publicKey = 'GVz6btatwlarmJiJRb5ZbMNPUbqXm11aJGi5aq277cc=';
      const nonce = 'AGubDg==';
      final folder = const CloudFolder(
        id: 'offline-folder',
        name: 'Only on this device',
        createdAtMs: 1,
        modifiedAtMs: 1,
        revision: 1,
        deleted: false,
      ).toEvent();
      final share = DeviceSyncEvent(
        kind: DeviceSyncKind.cloudCapability,
        key: 'offline-share',
        tsMs: 1,
        payload: const {'deleted': true},
      );
      await mount(
        tester,
        (_) async => document,
        offlineConfig:
            '[identity]\nalgo = "ed25519"\n'
            'public_key = "$publicKey"\nnonce = "$nonce"\n',
        prepareStorage: (storage) async {
          await writeMaterializedView(
            storage,
            'cloud.index.v1',
            jsonEncode([folder.toBody()]),
          );
          await storage.storeFile(
            'cloud.capability.events.v2',
            Uint8List.fromList(utf8.encode(jsonEncode([share.toBody()]))),
          );
        },
      );
      expect(find.text(l.transferContentsGroups(0, 2)), findsOneWidget);
      expect(find.text(l.transferEstimateIncomplete), findsOneWidget);
      await tester.ensureVisible(find.text(l.transferExportOpen));
      await tester.tap(find.text(l.transferExportOpen));
      await tester.pumpAndSettle();
      expect(document.finishing.isCompleted, isTrue);
      await tester.runAsync(() async {
        final header = await DataImporter.inspect(Stream.value(document.bytes));
        expect(
          header.nodeIdHex,
          BootstrapInvite(
            publicKey: base64Decode(publicKey),
            nonce: base64Decode(nonce),
          ).nodeId.hex,
        );
        final reader = await DataTransferReader.open(
          Stream.value(document.bytes),
        );
        try {
          final events = <String>[];
          await for (final record in reader.records()) {
            if (record.kind == TransferRecordKind.sync) {
              events.add(record.meta['b'] as String);
            }
          }
          expect(events, containsAll([folder.toBody(), share.toBody()]));
        } finally {
          await reader.close();
        }
      });
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'failed estimate does not keep spinner or disable export',
    (tester) async {
      final document = _Document()..release.complete();
      final storage = _PlanFaultStorage();
      await mount(tester, (_) async => document, fixtureStorage: storage);
      expect(find.text(l.transferEstimateUnknown), findsOneWidget);
      expect(find.text(l.transferRetryEstimate), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await tester.tap(find.text(l.transferExportOpen));
      await tester.pumpAndSettle();
      expect(document.finishing.isCompleted, isTrue);
      expect(document.writes, greaterThan(0));
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'pending estimate cannot hold the export button hostage',
    (tester) async {
      final document = _Document()..release.complete();
      final storage = _PlanFaultStorage()..gate = Completer<void>();
      try {
        await mount(
          tester,
          (_) async => document,
          fixtureStorage: storage,
          settle: false,
        );
        expect(storage.entered.isCompleted, isTrue);
        expect(find.text(l.transferEstimateUnknown), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        await tester.tap(find.text(l.transferExportOpen));
        await tester.pumpAndSettle();
        expect(document.finishing.isCompleted, isTrue);
        expect(storage.gate!.isCompleted, isFalse);
      } finally {
        storage.gate!.complete();
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'estimate deadline releases the spinner and allows a fresh count',
    (tester) async {
      final storage = _PlanFaultStorage()..gate = Completer<void>();
      try {
        await mount(
          tester,
          (_) async => null,
          fixtureStorage: storage,
          settle: false,
        );
        expect(storage.entered.isCompleted, isTrue);
        await tester.pump(const Duration(seconds: 31));
        await tester.pumpAndSettle();
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(find.text(l.transferEstimateUnknown), findsOneWidget);
        final retry = find.text(l.transferRetryEstimate);
        await tester.ensureVisible(retry);
        await tester.tap(retry);
        await tester.pumpAndSettle();
        expect(find.text(l.transferContentsGroups(0, 0)), findsOneWidget);
        expect(find.text(l.transferEstimateUnknown), findsNothing);
        expect(storage.gate!.isCompleted, isFalse);
      } finally {
        storage.gate!.complete();
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
      }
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
    'export reports omitted file contents after publishing the archive',
    (tester) async {
      final document = _Document()..release.complete();
      await mount(tester, (_) async => document);
      final manifest = ContentManifest.fromBytes(
        'not-downloaded.bin',
        Uint8List.fromList([1, 2, 3]),
      );
      await container
          .read(storageProvider)
          .storeFile(
            '$kContentManifestFilePrefix${manifest.contentId}',
            utf8.encode(jsonEncode(manifest.toJson())),
          );

      await tester.tap(find.text(l.transferExportOpen));
      await tester.pumpAndSettle();
      expect(document.finishing.isCompleted, isTrue);
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.textContaining(l.transferExportFilesSkipped(1)),
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'a linked device can export data when its identity keys are unavailable',
    (tester) async {
      final refused = _Document();
      final data = _Document()..release.complete();
      var selected = 0;
      await mount(
        tester,
        (_) async => ++selected == 1 ? refused : data,
        deviceId: NodeId(Uint8List(32)..fillRange(0, 32, 7)),
      );
      await container
          .read(storageProvider)
          .saveNodeConfig('[identity]\nkey = "fixture"');
      final includeIdentity = find.text(l.transferIncludeIdentity);
      final exportOpen = find.text(l.transferExportOpen);
      await tester.ensureVisible(includeIdentity);
      await tester.tap(includeIdentity);
      await tester.pumpAndSettle();
      await tester.ensureVisible(exportOpen);
      await tester.tap(exportOpen);
      await tester.pumpAndSettle();

      expect(refused.writes, 0);
      expect(refused.finishing.isCompleted, isFalse);
      expect(refused.aborts, 1);
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text(l.transferExportIdentityUnavailable),
        ),
        findsOneWidget,
      );

      await tester.ensureVisible(includeIdentity);
      await tester.tap(includeIdentity);
      await tester.pumpAndSettle();
      await tester.ensureVisible(exportOpen);
      await tester.tap(exportOpen);
      await tester.pumpAndSettle();
      expect(data.finishing.isCompleted, isTrue);
      await tester.runAsync(() async {
        final header = await DataImporter.inspect(Stream.value(data.bytes));
        expect(header.includesIdentity, isFalse);
      });
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'identity change aborts destination without waiting for its pending finish',
    (tester) async {
      final document = _Document();
      await mount(tester, (_) async => document);
      await tester.tap(find.text(l.transferExportOpen));
      for (var i = 0; i < 40 && !document.finishing.isCompleted; i++) {
        await tester.pump();
      }
      expect(document.finishing.isCompleted, isTrue);
      app.invalidateIdentity();
      await tester.pump();
      expect(document.aborts, 1);
      document.release.complete();
      await tester.pumpAndSettle();
      expect(document.aborts, 1);
      expect(find.text(l.transferIdentitySwitched), findsWidgets);
      expect(
        find.byWidgetPredicate(
          (w) => w is Text && (w.data ?? '').startsWith('Written:'),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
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
        final directory = Directory.systemTemp.createTempSync('xveil_import_');
        addTearDown(() => directory.deleteSync(recursive: true));
        final file = File('${directory.path}/archive.xveilbk');
        await mountImport(tester, (_) async => pickedArchive(file));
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
        file.writeAsBytesSync(out.takeBytes());

        await tester.tap(find.text(l.transferImportPick));
        await waitForText(tester, l.transferImportConfirmTitle);
        await tester.tap(find.text(l.transferImportAction));
        final summary = l.transferImportInterrupted(
          switchesIdentity
              ? l.transferIdentitySwitched
              : l.transferRefusedHasIdentity,
          1,
          0,
          0,
        );
        await waitForText(
          tester,
          switchesIdentity
              ? summary
              : '$summary\n${l.transferImportProfileSaved}',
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
