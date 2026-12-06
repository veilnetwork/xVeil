import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/core/document_export.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/domain/media_object.dart';
import 'package:xveil/features/spaces/space_post_media.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/group_service_providers.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/providers.dart';

class _AttachmentOwner extends AppController {
  int generation = 0;

  void invalidateIdentity() {
    generation++;
    state = state.copyWith();
  }

  @override
  AppState build() => const AppState(AppPhase.ready);

  @override
  IdentityLease leaseIdentity() => IdentityLease(null, generation, 0);

  @override
  bool holdsIdentity(IdentityLease lease) => lease.epoch == generation;
}

class _DelayedSource implements MessagingService {
  final path = Completer<String?>();
  var lookups = 0;

  @override
  Future<String?> verifiedGroupContentSourcePath(String contentId) {
    lookups++;
    return path.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoLocalAttachment implements Storage {
  _NoLocalAttachment({this.imageBytes, this.held = false});

  final Future<Uint8List?>? imageBytes;
  final bool held;

  @override
  Future<bool> hasFile(String fileId) async => held;

  @override
  Future<Uint8List?> loadFile(String fileId, {int? maxBytes}) async =>
      imageBytes;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ExportStorage extends _NoLocalAttachment {
  final entered = Completer<void>();
  final release = Completer<Uint8List?>();

  @override
  Future<bool> hasFile(String fileId) async => fileId == '33' * 32;

  @override
  Future<int?> fileSize(String fileId) async => fileId == '33' * 32 ? 3 : null;

  @override
  Future<Uint8List?> readFileRange(String fileId, int offset, int length) {
    entered.complete();
    return release.future;
  }
}

class _AttachmentFetch implements GroupService {
  int requests = 0;

  @override
  Future<bool> fetchGroupContent(
    NodeId groupId,
    String cid,
    NodeId holder,
  ) async {
    requests++;
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _photo = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+M9QDwADhgGAWjR9'
  'awAAAABJRU5ErkJggg==',
);

Widget _attachmentHost(ProviderContainer providers, {String kind = 'image'}) =>
    UncontrolledProviderScope(
      container: providers,
      child: MaterialApp(
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        home: Scaffold(
          body: MediaObjectList(
            spaceId: NodeId.fromHex('11' * 32),
            author: NodeId.fromHex('22' * 32),
            media: [
              MediaObject(
                contentId: '33' * 32,
                kind: kind,
                name: kind == 'image' ? 'photo.png' : 'file.bin',
              ),
            ],
          ),
        ),
      ),
    );

void main() {
  for (final decodedBeforeSwitch in [false, true]) {
    testWidgets('a preview belongs to the identity that read it '
        '(shown before switch=$decodedBeforeSwitch)', (tester) async {
      final prior = Completer<Uint8List?>();
      Storage storage = _NoLocalAttachment(imageBytes: prior.future);
      final providers = ProviderContainer(
        overrides: [
          storageProvider.overrideWith((_) => storage),
          messagingServiceProvider.overrideWithValue(_DelayedSource()),
          contentDownloadStatusProvider.overrideWith(
            (_, _) => (progress: null, pending: false, paused: false),
          ),
        ],
      );
      addTearDown(providers.dispose);
      await tester.pumpWidget(_attachmentHost(providers));
      if (decodedBeforeSwitch) {
        prior.complete(_photo);
        await tester.pumpAndSettle();
        expect(find.byType(Image), findsOneWidget);
      }

      final after = Completer<Uint8List?>();
      storage = _NoLocalAttachment(imageBytes: after.future);
      providers.invalidate(storageProvider);
      await tester.pump();
      if (!decodedBeforeSwitch) prior.complete(_photo);
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNothing);

      after.complete(_photo);
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final (sourceFound, changeIdentity) in [
    (true, false),
    (true, true),
    (false, false),
    (false, true),
  ]) {
    testWidgets('a delayed attachment stays with its tap '
        '(source found=$sourceFound, identity changed=$changeIdentity)', (
      tester,
    ) async {
      final directory = Directory.systemTemp.createTempSync('xveil-space-tap-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final image = File('${directory.path}/photo.png')
        ..writeAsBytesSync(_photo);
      final messaging = _DelayedSource();
      final owner = _AttachmentOwner();
      final fetch = _AttachmentFetch();
      final providers = ProviderContainer(
        overrides: [
          appControllerProvider.overrideWith(() => owner),
          storageProvider.overrideWithValue(_NoLocalAttachment()),
          messagingServiceProvider.overrideWithValue(messaging),
          contentDownloadStatusProvider.overrideWith(
            (_, _) => (progress: null, pending: false, paused: false),
          ),
          groupServiceProvider.overrideWithValue(fetch),
        ],
      );
      addTearDown(providers.dispose);
      providers.read(appControllerProvider);
      await tester.pumpWidget(_attachmentHost(providers));
      await tester.pumpAndSettle();
      await tester.tap(find.text('photo.png'));
      await tester.pump();
      expect(messaging.lookups, 1);
      if (changeIdentity) owner.generation++;
      messaging.path.complete(sourceFound ? image.path : null);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final previewOpened = find
          .byType(InteractiveViewer)
          .evaluate()
          .isNotEmpty;
      if (previewOpened) {
        tester.state<NavigatorState>(find.byType(Navigator)).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
      }
      await tester.pumpWidget(const SizedBox.shrink());
      expect(previewOpened, sourceFound && !changeIdentity);
      expect(fetch.requests, !sourceFound && !changeIdentity ? 1 : 0);
    });
  }

  testWidgets('a retired tap cannot hold or release a new identity’s tap', (
    tester,
  ) async {
    final oldSource = _DelayedSource();
    var source = oldSource;
    var storage = _NoLocalAttachment();
    final owner = _AttachmentOwner();
    final fetch = _AttachmentFetch();
    final providers = ProviderContainer(
      overrides: [
        appControllerProvider.overrideWith(() => owner),
        storageProvider.overrideWith((_) => storage),
        messagingServiceProvider.overrideWith((_) => source),
        groupServiceProvider.overrideWithValue(fetch),
        contentDownloadStatusProvider.overrideWith(
          (_, _) => (progress: null, pending: false, paused: false),
        ),
      ],
    );
    addTearDown(providers.dispose);
    await tester.pumpWidget(_attachmentHost(providers));
    await tester.pumpAndSettle();
    await tester.tap(find.text('photo.png'));
    await tester.pump();
    expect(oldSource.lookups, 1);

    owner.generation++;
    source = _DelayedSource();
    storage = _NoLocalAttachment();
    providers.invalidate(storageProvider);
    providers.invalidate(messagingServiceProvider);
    await tester.pumpAndSettle();
    await tester.tap(find.text('photo.png'));
    await tester.pump();
    expect(source.lookups, 1);

    oldSource.path.complete(null);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(fetch.requests, 0);

    source.path.complete(null);
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(fetch.requests, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a stored publication image can still be saved if it cannot decode',
    (tester) async {
      final providers = ProviderContainer(
        overrides: [
          appControllerProvider.overrideWith(_AttachmentOwner.new),
          storageProvider.overrideWithValue(
            _NoLocalAttachment(
              imageBytes: Future.value(Uint8List.fromList([1, 2, 3])),
              held: true,
            ),
          ),
          messagingServiceProvider.overrideWithValue(_DelayedSource()),
          contentDownloadStatusProvider.overrideWith(
            (_, _) => (progress: null, pending: false, paused: false),
          ),
        ],
      );
      addTearDown(providers.dispose);
      await tester.pumpWidget(_attachmentHost(providers));
      await tester.pumpAndSettle();
      await tester.tap(find.text('photo.png'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final dialog = find.byType(Dialog);
      expect(dialog, findsOneWidget);
      final preview = find.descendant(of: dialog, matching: find.byType(Image));
      await tester.runAsync(
        () => precacheImage(
          tester.widget<Image>(preview).image,
          tester.element(preview),
          onError: (_, _) {},
        ),
      );
      await tester.pump();
      expect(
        find.descendant(of: dialog, matching: find.text('Save as')),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final switchIdentity in [false, true]) {
    testWidgets(
      'publication export aborts a held destination (switch=$switchIdentity)',
      (tester) async {
        final owner = _AttachmentOwner();
        final storage = _ExportStorage();
        final providers = ProviderContainer(
          overrides: [
            appControllerProvider.overrideWith(() => owner),
            storageProvider.overrideWithValue(storage),
            messagingServiceProvider.overrideWithValue(_DelayedSource()),
            contentDownloadStatusProvider.overrideWith(
              (_, _) => (progress: null, pending: false, paused: false),
            ),
          ],
        );
        addTearDown(providers.dispose);
        final messenger = tester.binding.defaultBinaryMessenger;
        final calls = <String>[];
        final previousPlatform = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
          calls.add(call.method);
          return call.method == 'open' ? {'id': 'fixture'} : null;
        });
        try {
          await tester.pumpWidget(_attachmentHost(providers, kind: 'file'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('file.bin'));
          for (var i = 0; i < 40 && !storage.entered.isCompleted; i++) {
            await tester.pump();
          }
          expect(storage.entered.isCompleted, isTrue);
          expect(calls, ['open']);
          if (switchIdentity) {
            owner.invalidateIdentity();
          } else {
            await tester.pumpWidget(const SizedBox.shrink());
          }
          await tester.pump();
          expect(calls, ['open', 'abort']);
          storage.release.complete(Uint8List(3));
          await tester.pumpAndSettle();
          expect(calls, ['open', 'abort']);
          expect(tester.takeException(), isNull);
        } finally {
          if (!storage.release.isCompleted) storage.release.complete(null);
          await tester.pumpWidget(const SizedBox.shrink());
          messenger.setMockMethodCallHandler(documentExportChannel, null);
          debugDefaultTargetPlatformOverride = previousPlatform;
        }
      },
    );
  }

  testWidgets('an open publication image closes on identity switch', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync('xveil-space-view-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final photo = File('${directory.path}/photo.png')..writeAsBytesSync(_photo);
    var storage = _NoLocalAttachment();
    final source = _DelayedSource()..path.complete(photo.path);
    final owner = _AttachmentOwner();
    final providers = ProviderContainer(
      overrides: [
        appControllerProvider.overrideWith(() => owner),
        storageProvider.overrideWith((_) => storage),
        messagingServiceProvider.overrideWithValue(source),
        contentDownloadStatusProvider.overrideWith(
          (_, _) => (progress: null, pending: false, paused: false),
        ),
      ],
    );
    addTearDown(providers.dispose);
    await tester.pumpWidget(_attachmentHost(providers));
    await tester.pumpAndSettle();
    await tester.tap(find.text('photo.png'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(InteractiveViewer), findsOneWidget);

    owner.generation++;
    storage = _NoLocalAttachment();
    providers.invalidate(storageProvider);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final dialogClosed = find.byType(Dialog).evaluate().isEmpty;
    await tester.pumpWidget(const SizedBox.shrink());
    expect(dialogClosed, isTrue);
  });

  test(
    'Space publication media classification is stable and case-insensitive',
    () {
      expect(spacePostMediaKind('PHOTO.JPEG'), 'image');
      expect(spacePostMediaKind('clip.MOV'), 'video');
      expect(spacePostMediaKind('voice.OPUS'), 'audio');
      expect(spacePostMediaKind('archive.zip'), 'file');

      expect(spacePostMediaMimeType('PHOTO.JPEG'), 'image/jpeg');
      expect(spacePostMediaMimeType('clip.MOV'), 'video/quicktime');
      expect(spacePostMediaMimeType('voice.OPUS'), 'audio/opus');
      expect(spacePostMediaMimeType('archive.zip'), isNull);
    },
  );

  test('a picker that outlived its identity registers nothing', () {
    // report21 X21-M1. Both helpers awaited a file picker — which hands
    // control to the platform for as long as the user wants it — and only
    // THEN read `messagingServiceProvider`. In all-online mode the user can
    // switch identity while that dialog is up: every node stays running, so
    // the caller's own GroupService keeps working, and the blob was
    // registered against whoever was active by the time the picker closed.
    // The signed Space row then named a content id only the other identity
    // could read.
    //
    // A real file dialog cannot be driven from a test, so what is asserted is
    // the order: the lease and the service are taken BEFORE the await, and the
    // lease is checked after it.
    for (final path in [
      'lib/features/spaces/space_post_media.dart',
      'lib/features/spaces/space_avatar.dart',
    ]) {
      final src = File(path).readAsStringSync();
      final lease = src.indexOf('final lease = app.leaseIdentity();');
      final service = src.indexOf(
        'final messaging = ref.read(messagingServiceProvider);',
      );
      final picker = src.indexOf('await FilePicker.pickFiles(');
      final check = src.indexOf('app.holdsIdentity(lease)');

      expect(lease, greaterThan(-1), reason: '$path takes no identity lease');
      expect(picker, greaterThan(-1), reason: '$path no longer picks files');
      expect(
        lease,
        lessThan(picker),
        reason:
            '$path takes its lease AFTER the picker, which is after the '
            'switch it exists to notice',
      );
      expect(
        service,
        lessThan(picker),
        reason:
            '$path reads the messaging service after the picker, so the '
            'blob goes to whoever is active by then rather than to the '
            'identity the caller is signing for',
      );
      expect(
        check,
        greaterThan(picker),
        reason: '$path never checks its lease once the picker returns',
      );
    }
  });
}
