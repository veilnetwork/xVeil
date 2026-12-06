import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart' as crypto;
import 'package:file_picker/file_picker.dart';
import 'package:file_picker/src/platform/file_picker_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException, SystemChannels;
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/core/document_export.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/domain/cloud.dart';
import 'package:xveil/domain/cloud_capability.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/cloud_collection_crdt.dart';
import 'package:xveil/domain/cloud_document.dart';
import 'package:xveil/domain/cloud_document_replication.dart';
import 'package:xveil/domain/content_manifest.dart';
import 'package:xveil/domain/device_sync.dart';
import 'package:xveil/state/cloud_capability_service.dart';
import 'package:xveil/state/public_directory_service.dart';
import 'package:xveil/state/public_directory_providers.dart';
import 'package:xveil/state/providers.dart' show storageProvider;
import 'package:xveil/features/storage/cloud_item_actions.dart';
import 'package:xveil/features/storage/cloud_storage_screen.dart';
import 'package:xveil/features/storage/cloud_note_editor.dart';
import 'package:xveil/features/chat/message_markdown.dart';
import 'package:xveil/features/storage/cloud_collection_editor.dart';
import 'package:xveil/features/storage/cloud_shared_document_editor.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/cloud_service.dart';
import 'package:xveil/state/cloud_document_envelope_service.dart';
import 'package:xveil/state/cloud_document_crypto.dart';
import 'package:xveil/state/cloud_document_providers.dart';
import 'package:xveil/state/cloud_document_replication_service.dart';
import 'package:xveil/state/cloud_document_store.dart';
import 'package:xveil/data/transport/veil_mailbox.dart';

import 'support/fake_hv_container.dart';

class _CloudIndexWriteFailure extends HiddenVolumeStorage {
  _CloudIndexWriteFailure()
    : super(({required password, required create}) => FakeKvLogStore());

  bool refuseNext = false;
  String refusedKey = 'cloud.index.v1.active';

  @override
  Future<void> putSetting(String key, String value) {
    if (refuseNext && key == refusedKey) {
      refuseNext = false;
      return Future.error(
        const FileSystemException(
          'write failed',
          '/storage/cloud-index',
          OSError('No space left on device', 28),
        ),
      );
    }
    return super.putSetting(key, value);
  }
}

class _Sync implements CloudSyncPort {
  final _changes = StreamController<void>.broadcast();
  final rows = <DeviceSyncRecord>[];
  Future<void> Function()? beforeRecords;

  @override
  NodeId get selfId => NodeId(Uint8List(32)..[0] = 7);

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<List<NodeId>> members() async => [selfId];

  @override
  Future<List<DeviceSyncRecord>> records() async {
    final before = beforeRecords;
    if (before != null) await before();
    return [...rows];
  }

  @override
  Future<bool> postItem(CloudItem item) async {
    rows.add((event: item.toEvent(), author: selfId));
    return true;
  }

  @override
  Future<bool> postFolder(CloudFolder folder) async {
    rows.add((event: folder.toEvent(), author: selfId));
    return true;
  }

  @override
  Future<bool> postClaim(CloudReplicaClaim claim) async {
    rows.add((event: claim.toEvent(), author: selfId));
    return true;
  }

  @override
  void vouchForContent(Future<Set<String>> Function() ids) {}

  @override
  bool get fetchesFromRoster => false;

  @override
  Future<bool> fetch(String contentId, NodeId holder) async => false;

  @override
  Future<void> close() async => unawaited(_changes.close());

  void inject(CloudItem item, NodeId author) {
    rows.add((event: item.toEvent(), author: author));
    _changes.add(null);
  }
}

/// Compact in-memory capability network routing datagrams between endpoints
/// by (servicePublicKey, appId, endpointId) — mirrors the service test fake.
class _CapEndpoint implements CloudCapabilityEndpointPort {
  _CapEndpoint(this.servicePublicKey, this.appId, this.endpointId, this._net);
  @override
  final Uint8List servicePublicKey;
  @override
  final Uint8List appId;
  @override
  final int endpointId;
  final _CapNetwork _net;
  final controller = StreamController<Uint8List>.broadcast();
  bool closed = false;
  @override
  Stream<Uint8List> get messages => controller.stream;
  @override
  Future<void> sendAnonymous({
    required Uint8List servicePublicKey,
    required Uint8List targetAppId,
    required int targetEndpointId,
    required Uint8List data,
  }) async {
    for (final endpoint in _net.endpoints) {
      if (!endpoint.closed &&
          _bytesEqual(endpoint.servicePublicKey, servicePublicKey) &&
          _bytesEqual(endpoint.appId, targetAppId) &&
          endpoint.endpointId == targetEndpointId) {
        scheduleMicrotask(
          () => endpoint.controller.add(Uint8List.fromList(data)),
        );
      }
    }
  }

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    await controller.close();
  }
}

class _CapNetwork implements CloudCapabilityNetworkPort {
  final endpoints = <_CapEndpoint>[];
  @override
  Future<CloudCapabilityEndpointPort> host({
    required Uint8List identitySeed,
    required String alias,
    required int endpointId,
    required int providerSlot,
    bool transient = false,
    int extraProviderSlots = 0,
  }) async {
    final serviceKey = Uint8List.fromList(
      crypto.sha256.convert(identitySeed).bytes,
    );
    final appId = Uint8List.fromList(
      crypto.sha256.convert(utf8.encode(alias)).bytes,
    );
    identitySeed.fillRange(0, identitySeed.length, 0);
    final endpoint = _CapEndpoint(serviceKey, appId, endpointId, this);
    endpoints.add(endpoint);
    return endpoint;
  }

  @override
  Future<Uint8List> capabilityAppId({
    required String alias,
    required int endpointId,
  }) async =>
      Uint8List.fromList(crypto.sha256.convert(utf8.encode(alias)).bytes);
}

class _DirectoryFixture implements PublicDirectoryService {
  _DirectoryFixture(this._status);
  final _changes = StreamController<PublicDirectoryStatus>.broadcast();
  PublicDirectoryStatus _status;
  @override
  PublicDirectoryStatus get status => _status;
  set status(PublicDirectoryStatus value) {
    _status = value;
    _changes.add(value);
  }
  @override
  Stream<PublicDirectoryStatus> get statusChanges => _changes.stream;
  Completer<void>? startGate;
  int starts = 0;
  bool withdrawalSucceeds = false;
  int attempts = 0;
  PublicDirectoryPublishResult publishResult =
      const PublicDirectoryPublishResult(accepted: true, published: true);

  @override
  Future<void> start() async {
    starts++;
    await startGate?.future;
  }

  @override
  Future<PublicDirectoryStatus> withdraw() async {
    attempts++;
    final previous = status;
    status = withdrawalSucceeds
        ? const PublicDirectoryStatus()
        : previous.pendingWithdrawal();
    return previous;
  }

  @override
  Future<PublicDirectoryStatus?> withdrawIfFolder(String folderId) async =>
      status.folderId == folderId ? withdraw() : null;

  @override
  Future<PublicDirectoryPublishResult> publishWithStatus({
    required String folderId,
    required String shareId,
    required String link,
    required String title,
  }) async {
    if (publishResult.accepted) {
      status = PublicDirectoryStatus(
        folderId: folderId, shareId: shareId, link: link, title: title,
        publicationPending: !publishResult.published,
      );
    }
    return publishResult;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ShareFixture implements CloudCapabilityService {
  Completer<void>? restoreGate;
  bool started = false;
  bool revokeResult = false;
  bool cleanupPending = false;
  bool refreshResult = false;
  bool failLookup = false;
  bool historyRecorded = true;
  CloudShareHostingState hostingState = CloudShareHostingState.ready;
  int folderLookups = 0;
  int fileCreations = 0;
  int folderCreations = 0;
  int revocations = 0;
  int refreshes = 0;
  List<CloudFolderListingEntry>? lastListing;
  final files = <CloudPublicShare>[];
  final folders = <CloudFolderShareInfo>[];

  @override
  Future<void> start() async {
    await restoreGate?.future;
    if (failLookup) throw StateError('fixture registry unavailable');
    started = true;
  }

  @override
  List<CloudFolderShareInfo> listFolderShares() {
    folderLookups++;
    return started ? List.of(folders) : const [];
  }

  @override
  Future<List<CloudFolderShareInfo>> listFolderSharesSettled() async {
    await start();
    return listFolderShares();
  }

  @override
  Future<List<CloudPublicShare>> listShares() async {
    await start();
    return List.of(files);
  }

  @override
  Future<CloudPublicShare> createShare(
    CloudItem item, {
    Duration lifetime = CloudCapabilityService.defaultLifetime,
  }) async {
    fileCreations++;
    final share = CloudPublicShare(
      shareId: 'fixture-file-share',
      itemId: item.id,
      contentId: item.contentId!,
      link: 'fixture://file',
      expiresAtMs: 1,
      historyRecorded: historyRecorded,
      hostingState: hostingState,
    );
    files.add(share);
    return share;
  }

  @override
  Future<CloudFolderShareInfo> createFolderShare({
    required String folderId,
    required String folderName,
    required List<CloudFolderListingEntry> entries,
    Duration lifetime = CloudCapabilityService.defaultLifetime,
  }) async {
    folderCreations++;
    final share = CloudFolderShareInfo(
      shareId: 'fixture-folder-share',
      folderId: folderId,
      folderName: folderName,
      link: 'fixture://folder',
      listingRevision: 1,
      hostingState: hostingState,
      expiresAtMs: 1,
    );
    folders.add(share);
    return share;
  }

  @override
  Future<bool> revoke(String shareId) async {
    revocations++;
    if (revokeResult) files.removeWhere((s) => s.shareId == shareId);
    return revokeResult;
  }

  @override
  Future<bool> revokeFolderShare(String shareId) async {
    revocations++;
    if (revokeResult) folders.removeWhere((s) => s.shareId == shareId);
    return revokeResult;
  }

  @override
  Future<CloudShareRevocationResult> revokeWithStatus(String shareId) async =>
      CloudShareRevocationResult(
        revoked: await revoke(shareId),
        cleanupPending: cleanupPending,
      );

  @override
  Future<CloudShareRevocationResult> revokeFolderShareWithStatus(
    String shareId,
  ) async => CloudShareRevocationResult(
    revoked: await revokeFolderShare(shareId),
    cleanupPending: cleanupPending,
  );

  @override
  Future<bool> refreshFolderShare(
    String shareId, {
    required String folderName,
    required List<CloudFolderListingEntry> entries,
  }) async {
    refreshes++;
    lastListing = entries;
    return refreshResult;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CapRandom implements Random {
  _CapRandom(this.value);
  int value;
  @override
  bool nextBool() => nextInt(2) == 1;
  @override
  double nextDouble() => nextInt(1 << 24) / (1 << 24);
  @override
  int nextInt(int max) {
    value = (value * 1664525 + 1013904223) & 0x7fffffff;
    return value % max;
  }
}

bool _bytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

class _DocumentSigner implements CloudDocumentSigner {
  _DocumentSigner(this.selfId);

  @override
  final NodeId selfId;

  @override
  CloudDocumentRoot signRoot(CloudDocumentRoot unsigned) =>
      unsigned.withSignature(
        Uint8List(64)..fillRange(0, 64, 7),
        Uint8List(32)..fillRange(0, 32, 7),
      );

  @override
  CloudDocumentControlEntry signControl(CloudDocumentControlEntry unsigned) =>
      unsigned.withSignature(
        Uint8List(64)..fillRange(0, 64, 7),
        Uint8List(32)..fillRange(0, 32, 7),
      );

  @override
  CloudDocumentOperation signOperation(CloudDocumentOperation unsigned) =>
      unsigned.withSignature(
        Uint8List(64)..fillRange(0, 64, 7),
        Uint8List(32)..fillRange(0, 32, 7),
      );

  @override
  CloudDocumentQuiescenceAck signQuiescenceAck(
    CloudDocumentQuiescenceAck unsigned,
  ) => unsigned.withSignature(
    Uint8List(64)..fillRange(0, 64, 7),
    Uint8List(32)..fillRange(0, 32, 7),
  );
}

Future<void> _pumpTransition(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> _pumpUntilFound(WidgetTester tester, Finder finder) async {
  for (var attempt = 0; attempt < 50; attempt++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (finder.evaluate().isNotEmpty) return;
  }
}

String _hexFill(int byte) => List.filled(
  32,
  byte,
).map((value) => value.toRadixString(16).padLeft(2, '0')).join();

/// The cloud root keeps its actions in a single labelled menu — seven icon-only
/// buttons left the title rendering as one character. Tests open the menu the
/// way a person does.
Future<void> openCloudMenu(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('cloud-menu')));
  await tester.pumpAndSettle();
}

void main() {
  Future<({CloudService service, CloudFolder folder, CloudItem item, Future<void> Function() close})> shareCloud(
    WidgetTester tester, {
    bool fileInsideFolder = false,
  }) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'fixture', createIfMissing: true);
    final service = CloudService(storage, _Sync(), contentReceived: const Stream.empty(), integrityChecks: false);
    Future<void>? closing;
    Future<void> close() => closing ??= service.close().then((_) => storage.close());
    // Widget tests own a fake clock. Close while it is still being pumped;
    // the tearDown is only the best-effort fallback for an earlier assertion.
    addTearDown(() => unawaited(close()));
    final folder = await service.createFolder('Fixture folder');
    final bytes = Uint8List.fromList([1, 2, 3]);
    final item = await service.importContent(
      name: 'fixture.bin',
      size: bytes.length,
      folderId: fileInsideFolder ? folder.id : null,
      readRange: (offset, length) async => Uint8List.sublistView(bytes, offset, offset + length),
    );
    return (service: service, folder: folder, item: item, close: close);
  }

  Future<AppL10n> showShareCloud(
    WidgetTester tester,
    CloudService cloud,
    _ShareFixture capabilities, {
    PublicDirectoryService? directory,
    HiddenVolumeStorage? localStorage,
  }) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        cloudServiceProvider.overrideWithValue(cloud),
        cloudCapabilityServiceProvider.overrideWithValue(capabilities),
        if (directory != null)
          publicDirectoryServiceProvider.overrideWithValue(directory),
        if (localStorage != null) storageProvider.overrideWithValue(localStorage),
      ],
      child: const MaterialApp(
        locale: Locale('en'),
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        home: CloudStorageScreen(),
      ),
    ));
    await tester.pumpAndSettle();
    return AppL10n.of(tester.element(find.byType(CloudStorageScreen)));
  }

  Future<void> selectShare(WidgetTester tester, AppL10n l, String id, {bool folder = false}) async {
    await tester.tap(find.byKey(ValueKey('cloud-${folder ? 'folder' : 'item'}-menu-$id')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(folder ? l.cloudFolderShare : l.cloudPublicLink));
    await tester.pump();
  }

  testWidgets(
    'directory menu follows late service restore and subsequent status changes',
    (tester) async {
      final fixture = await shareCloud(tester, fileInsideFolder: true);
      PublicDirectoryService? active;
      final directory = _DirectoryFixture(const PublicDirectoryStatus())
        ..startGate = Completer<void>();
      final container = ProviderContainer(retry: (_, _) => null, overrides: [
        cloudServiceProvider.overrideWithValue(fixture.service),
        cloudCapabilityServiceProvider.overrideWithValue(_ShareFixture()),
        publicDirectoryServiceProvider.overrideWith((_) => active),
      ]);
      addTearDown(container.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          locale: Locale('en'),
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: CloudStorageScreen(),
        ),
      ));
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(CloudStorageScreen)));
      final menu = find.byKey(ValueKey('cloud-folder-menu-${fixture.folder.id}'));
      Future<void> openMenu() async {
        await tester.tap(menu);
        await tester.pumpAndSettle();
      }
      Future<void> closeMenu() async {
        tester.state<NavigatorState>(find.byType(Navigator)).pop();
        await tester.pumpAndSettle();
      }

      // The signer and capability service arrive after the screen.
      active = directory;
      container.invalidate(publicDirectoryServiceProvider);
      await tester.pumpAndSettle();
      expect(directory.starts, 1);
      await openMenu();
      expect(find.text(l.cloudPublicDirPublish), findsNothing);
      expect(find.text(l.cloudPublicDirUnpublish), findsNothing);
      await closeMenu();
      // Refusal is not an empty directory; retry the read explicitly.
      directory.startGate!.completeError(StateError('fixture read refused'));
      await tester.pumpAndSettle();
      await openMenu();
      expect(find.text(l.cloudPublicDirPublish), findsNothing);
      expect(find.text(l.cloudPublicDirUnpublish), findsNothing);
      directory.startGate = Completer<void>();
      await tester.tap(find.textContaining(l.cloudPublicDirStateUnavailable));
      await tester.pumpAndSettle();
      expect(directory.starts, 2);
      directory.status = PublicDirectoryStatus(
        folderId: fixture.folder.id, shareId: 'directory', link: 'fixture://dir',
      );
      directory.startGate!.complete();
      await tester.pumpAndSettle();
      await openMenu();
      expect(find.text(l.cloudPublicDirUnpublish), findsOneWidget);
      expect(find.text(l.cloudPublicDirPublish), findsNothing);
      // A stale menu must not withdraw a different folder.
      directory.status = const PublicDirectoryStatus(
        folderId: 'other-folder', shareId: 'other-directory', link: 'fixture://other',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.cloudPublicDirUnpublish));
      await tester.pumpAndSettle();
      expect(directory.attempts, 0);
      directory.status = const PublicDirectoryStatus();
      await tester.pumpAndSettle();
      await openMenu();
      expect(find.text(l.cloudPublicDirPublish), findsOneWidget);
      expect(find.text(l.cloudPublicDirUnpublish), findsNothing);
      await closeMenu();
      await tester.pumpWidget(const SizedBox());
      unawaited(fixture.close());
      await tester.pump();
    },
  );

  testWidgets('pending public publication retains the saved share', (tester) async {
    final fixture = await shareCloud(tester, fileInsideFolder: true);
    final directory = _DirectoryFixture(const PublicDirectoryStatus())
      ..publishResult = const PublicDirectoryPublishResult(accepted: true, published: false);
    final caps = _ShareFixture();
    final l = await showShareCloud(tester, fixture.service, caps, directory: directory);
    await tester.tap(find.byKey(ValueKey('cloud-folder-menu-${fixture.folder.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.cloudPublicDirPublish));
    await _pumpTransition(tester);
    await tester.tap(find.text(l.cloudPublicDirConfirm));
    await tester.pumpAndSettle();
    expect(find.text(l.cloudPublicDirPublishPending), findsOneWidget);
    expect(find.text(l.cloudPublicDirPublished), findsNothing);
    expect(caps.folderCreations, 1);
    expect(caps.revocations, 0);
    expect(directory.status.publicationPending, isTrue);
    await tester.pumpWidget(const SizedBox());
    unawaited(fixture.close());
    await tester.pump();
  });

  testWidgets(
    'unconfirmed directory withdrawal is not success or permission to delete',
    (tester) async {
      final fixture = await shareCloud(tester, fileInsideFolder: true);
      final directory = _DirectoryFixture(
        PublicDirectoryStatus(
          folderId: fixture.folder.id,
          shareId: 'fixture-directory',
          link: 'fixture://directory',
          title: 'Fixture',
        ),
      );
      final l = await showShareCloud(
        tester,
        fixture.service,
        _ShareFixture(),
        directory: directory,
      );
      final menu = find.byKey(
        ValueKey('cloud-folder-menu-${fixture.folder.id}'),
      );
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.cloudPublicDirUnpublish));
      await tester.pumpAndSettle();
      expect(find.text(l.cloudPublicDirWithdrawPending), findsOneWidget);
      expect(find.text(l.cloudPublicDirUnpublished), findsNothing);
      expect(directory.attempts, 1);

      Future<void> delete() async {
        await tester.tap(menu);
        await tester.pumpAndSettle();
        await tester.tap(find.text(l.cloudFolderDelete));
        await _pumpTransition(tester);
        await tester.tap(
          find.widgetWithText(FilledButton, l.cloudFolderDelete),
        );
        await tester.pumpAndSettle();
      }

      await delete();
      expect(
        fixture.service.listFolders().any(
          (folder) => folder.id == fixture.folder.id,
        ),
        isTrue,
      );
      expect(directory.attempts, 2);
      directory.withdrawalSucceeds = true;
      await delete();
      expect(
        fixture.service.listFolders().any(
          (folder) => folder.id == fixture.folder.id,
        ),
        isFalse,
      );
      expect(directory.attempts, 3);
      await tester.pumpWidget(const SizedBox());
      unawaited(fixture.close());
      await tester.pump();
    },
  );

  testWidgets(
    'saved published folder is protected before directory service exists',
    (tester) async {
      final fixture = await shareCloud(tester);
      final local = FakeHvContainer().storage();
      await local.open(password: 'fixture-local', createIfMissing: true);
      addTearDown(() => unawaited(local.close()));
      await local.putSetting(
        'publicdir.published.v1',
        jsonEncode({
          'folderId': fixture.folder.id,
          'shareId': 'fixture-directory',
          'link': 'fixture://directory',
          'title': 'Fixture',
        }),
      );
      final l = await showShareCloud(
        tester,
        fixture.service,
        _ShareFixture(),
        localStorage: local,
      );
      await tester.tap(
        find.byKey(ValueKey('cloud-folder-menu-${fixture.folder.id}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.cloudFolderDelete));
      await _pumpTransition(tester);
      await tester.tap(find.widgetWithText(FilledButton, l.cloudFolderDelete));
      await tester.pumpAndSettle();
      expect(find.text(l.cloudPublicDirWithdrawPending), findsOneWidget);
      expect(
        fixture.service.listFolders().any(
          (folder) => folder.id == fixture.folder.id,
        ),
        isTrue,
      );
      await tester.pumpWidget(const SizedBox());
      unawaited(fixture.close());
      unawaited(local.close());
      await tester.pump();
    },
  );

  testWidgets('folder share awaits restoration and does not claim a refused update', (tester) async {
    final fixture = await shareCloud(tester);
    final gate = Completer<void>();
    final caps = _ShareFixture()..restoreGate = gate;
    caps.folders.add(CloudFolderShareInfo(
      shareId: 'existing-folder',
      folderId: fixture.folder.id,
      folderName: fixture.folder.name,
      link: 'fixture://existing-folder',
      listingRevision: 1,
      expiresAtMs: 1, hostingState: CloudShareHostingState.ready,
    ));
    final l = await showShareCloud(tester, fixture.service, caps);
    await selectShare(tester, l, fixture.folder.id, folder: true);
    await tester.pump(const Duration(milliseconds: 350));
    expect(caps.folderLookups, 0);
    expect(caps.folderCreations, 0);
    gate.complete();
    await _pumpTransition(tester);
    expect(find.text(l.cloudFolderShareExisting), findsOneWidget);
    expect(caps.folderCreations, 0);

    await tester.tap(find.text(l.cloudFolderShareRefresh));
    await tester.pumpAndSettle();
    expect(caps.refreshes, 1);
    expect(caps.lastListing, isEmpty); // an empty listing is a real withdrawal
    expect(find.text(l.cloudFolderShareRefreshFailed), findsOneWidget);
    expect(find.text(l.cloudFolderShareRefreshed), findsNothing);

    caps.refreshResult = true;
    await selectShare(tester, l, fixture.folder.id, folder: true);
    await _pumpTransition(tester);
    await tester.tap(find.text(l.cloudFolderShareRefresh));
    await tester.pumpAndSettle();
    expect(caps.refreshes, 2);
    expect(find.text(l.cloudFolderShareRefreshed), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    unawaited(fixture.close());
    await tester.pump();
  });

  testWidgets('file link revocation reports the actual service result', (tester) async {
    final fixture = await shareCloud(tester);
    final caps = _ShareFixture();
    caps.files.add(CloudPublicShare(
      shareId: 'existing-file', itemId: fixture.item.id, contentId: fixture.item.contentId!,
      link: 'fixture://existing-file', expiresAtMs: 1, historyRecorded: true, hostingState: CloudShareHostingState.ready,
    ));
    final l = await showShareCloud(tester, fixture.service, caps);
    await selectShare(tester, l, fixture.item.id);
    await _pumpTransition(tester);
    await tester.tap(find.text(l.cloudPublicRevoke));
    await tester.pumpAndSettle();
    expect(caps.revocations, 1);
    expect(caps.files, hasLength(1));
    expect(find.text(l.cloudFolderShareRevokeFailed), findsOneWidget);
    expect(find.text(l.cloudPublicRevoked), findsNothing);

    caps.revokeResult = true;
    await selectShare(tester, l, fixture.item.id);
    await _pumpTransition(tester);
    await tester.tap(find.text(l.cloudPublicRevoke));
    await tester.pumpAndSettle();
    expect(caps.revocations, 2);
    expect(caps.files, isEmpty);
    expect(find.text(l.cloudPublicRevoked), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    unawaited(fixture.close());
    await tester.pump();
  });

  for (final folder in [false, true]) {
    testWidgets('created link remains recoverable after clipboard refusal, folder=$folder', (tester) async {
      final fixture = await shareCloud(tester, fileInsideFolder: folder);
      final caps = _ShareFixture();
      var refuse = true;
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            if (refuse) throw PlatformException(code: 'fixture-copy-refusal');
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final l = await showShareCloud(tester, fixture.service, caps);
      final id = folder ? fixture.folder.id : fixture.item.id;
      await selectShare(tester, l, id, folder: folder);
      await tester.pumpAndSettle();
      expect(find.text(l.cloudShareCreatedCopyUnconfirmed), findsOneWidget);
      expect(find.text(folder ? l.cloudFolderShareFailed : l.cloudPublicFailed), findsNothing);
      expect(folder ? caps.folderCreations : caps.fileCreations, 1);
      expect(copied, isNull);
      refuse = false;
      await selectShare(tester, l, id, folder: folder);
      await _pumpTransition(tester);
      await tester.tap(find.text(l.cloudPublicCopy));
      await tester.pumpAndSettle();
      expect(folder ? caps.folderCreations : caps.fileCreations, 1);
      expect(copied, folder ? 'fixture://folder' : 'fixture://file');
      expect(find.text(l.cloudPublicCopied), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    unawaited(fixture.close());
    await tester.pump();
    });
  }

  for (final folder in [false, true]) {
    testWidgets(
      'confirmed revoke reports pending cleanup separately, folder=$folder',
      (tester) async {
        final fixture = await shareCloud(tester, fileInsideFolder: folder);
        final caps = _ShareFixture()
          ..revokeResult = true
          ..cleanupPending = true;
        if (folder) {
          await caps.createFolderShare(
            folderId: fixture.folder.id,
            folderName: fixture.folder.name,
            entries: [],
          );
        } else {
          await caps.createShare(fixture.item);
        }
        final l = await showShareCloud(tester, fixture.service, caps);
        await selectShare(
          tester,
          l,
          folder ? fixture.folder.id : fixture.item.id,
          folder: folder,
        );
        await _pumpTransition(tester);
        await tester.tap(
          find.text(folder ? l.cloudFolderShareRevoke : l.cloudPublicRevoke),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining(
            folder ? l.cloudFolderShareRevoked : l.cloudPublicRevoked,
          ),
          findsOneWidget,
        );
        expect(find.textContaining(l.cloudShareCleanupPending), findsOneWidget);
        expect(find.text(l.cloudFolderShareRevokeFailed), findsNothing);
        expect(folder ? caps.folders : caps.files, isEmpty);
        await tester.pumpWidget(const SizedBox());
        unawaited(fixture.close());
        await tester.pump();
      },
    );
  }

  for (final folder in [false, true]) {
    testWidgets(
      'saved link warns separately about pending hosting, folder=$folder',
      (tester) async {
        final fixture = await shareCloud(tester, fileInsideFolder: folder);
        final caps = _ShareFixture()
          ..hostingState = CloudShareHostingState.pending;
        final l = await showShareCloud(tester, fixture.service, caps);
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (_) async => null,
        );
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        final id = folder ? fixture.folder.id : fixture.item.id;
        await selectShare(tester, l, id, folder: folder);
        await tester.pumpAndSettle();
        expect(find.textContaining(l.cloudShareHostingPending), findsOneWidget);
        expect(
          find.textContaining(
            folder ? l.cloudFolderShareCreated : l.cloudPublicCopied,
          ),
          findsOneWidget,
        );
        expect(folder ? caps.folderCreations : caps.fileCreations, 1);

        await selectShare(tester, l, id, folder: folder);
        await _pumpTransition(tester);
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text(l.cloudShareHostingPending),
          ),
          findsOneWidget,
        );
        await tester.tap(find.text(l.cloudPublicCopy));
        await tester.pumpAndSettle();
        expect(folder ? caps.folderCreations : caps.fileCreations, 1);
        await tester.pumpWidget(const SizedBox());
        unawaited(fixture.close());
        await tester.pump();
      },
    );
  }

  testWidgets('file link shows unconfirmed history separately from copy', (tester) async {
    final fixture = await shareCloud(tester);
    final caps = _ShareFixture()..historyRecorded = false;
    final l = await showShareCloud(tester, fixture.service, caps);
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await selectShare(tester, l, fixture.item.id, folder: false);
    await tester.pumpAndSettle();
    expect(copied, 'fixture://file');
    expect(find.textContaining(l.cloudShareHistoryUnconfirmed), findsOneWidget);
    expect(find.textContaining(l.cloudPublicCopied), findsOneWidget);
    expect(caps.fileCreations, 1);

    await selectShare(tester, l, fixture.item.id, folder: false);
    await _pumpTransition(tester);
    expect(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text(l.cloudShareHistoryUnconfirmed),
    ), findsOneWidget);
    await tester.tap(find.text(l.cloudPublicCopy));
    await tester.pumpAndSettle();
    expect(caps.fileCreations, 1);
    await tester.pumpWidget(const SizedBox());
    unawaited(fixture.close());
    await tester.pump();
  });

  testWidgets('a retired cloud share dialog cannot act on the next service', (tester) async {
    final fixture = await shareCloud(tester);
    final old = _ShareFixture();
    final next = _ShareFixture();
    old.folders.add(CloudFolderShareInfo(
      shareId: 'old-folder', folderId: fixture.folder.id, folderName: fixture.folder.name,
      link: 'fixture://old-folder', listingRevision: 1, expiresAtMs: 1, hostingState: CloudShareHostingState.ready,
    ));
    var active = old;
    final container = ProviderContainer(overrides: [
      cloudServiceProvider.overrideWithValue(fixture.service),
      cloudCapabilityServiceProvider.overrideWith((_) => active),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        home: CloudStorageScreen(),
      ),
    ));
    await tester.pumpAndSettle();
    final l = AppL10n.of(tester.element(find.byType(CloudStorageScreen)));
    await selectShare(tester, l, fixture.folder.id, folder: true);
    await _pumpTransition(tester);
    expect(find.text(l.cloudFolderShareExisting), findsOneWidget);
    active = next;
    container.invalidate(cloudCapabilityServiceProvider);
    await tester.pumpAndSettle();
    expect(find.text(l.cloudFolderShareExisting), findsNothing);
    expect(find.text('fixture://old-folder'), findsNothing);
    expect(old.revocations, 0);
    expect(old.refreshes, 0);
    expect(next.revocations, 0);
    expect(next.folderCreations, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    unawaited(fixture.close());
    await tester.pump();
  });

  testWidgets('unreadable share registry does not create another link', (tester) async {
    final fixture = await shareCloud(tester);
    final caps = _ShareFixture()..failLookup = true;
    final l = await showShareCloud(tester, fixture.service, caps);
    await selectShare(tester, l, fixture.item.id);
    await tester.pumpAndSettle();
    expect(find.text(l.cloudShareLookupFailed), findsOneWidget);
    expect(caps.fileCreations, 0);
    await tester.pumpWidget(const SizedBox());
    unawaited(fixture.close());
    await tester.pump();
  });

  test('image import uses the same bytes for the file and preview', () async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    final dir = await Directory.systemTemp.createTemp('xveil-cloud-picker-');
    addTearDown(() => dir.delete(recursive: true));
    final picked = File('${dir.path}/picture.png');
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const ui.Color(0xff4080c0), ui.BlendMode.src);
    final picture = recorder.endRecording();
    final source = await picture.toImage(2, 192);
    addTearDown(picture.dispose);
    addTearDown(source.dispose);
    final encoded = (await source.toByteData(format: ui.ImageByteFormat.png))!;
    final png = encoded.buffer.asUint8List(
      encoded.offsetInBytes,
      encoded.lengthInBytes,
    );
    await picked.writeAsBytes(png);

    final previous = FilePickerPlatform.instance;
    final picker = FilePickerMacOS();
    final messenger = binding.defaultBinaryMessenger;
    FilePickerPlatform.instance = picker;
    messenger.setMockMethodCallHandler(picker.methodChannel, (call) async {
      expect(call.method, 'pickFiles');
      return [picked.path];
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(picker.methodChannel, null);
      FilePickerPlatform.instance = previous;
    });

    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    addTearDown(storage.close);
    final edited = Uint8List.fromList(png)..[0] = 0;
    final sync = _Sync();
    sync.beforeRecords = () async {
      sync.beforeRecords = null;
      await picked.writeAsBytes(edited, flush: true);
    };
    final service = CloudService(
      storage,
      sync,
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    addTearDown(service.close);

    final item = (await importPickedCloudFile(service))!;
    expect(await picked.readAsBytes(), orderedEquals(edited));
    expect(await storage.loadFile(item.contentId!), orderedEquals(png));

    final thumbnail = await storage.loadFile(item.thumbContentId!);
    final codec = await ui.instantiateImageCodec(thumbnail!);
    try {
      final frame = await codec.getNextFrame();
      try {
        expect(frame.image.width, 1);
        expect(frame.image.height, 96);
      } finally {
        frame.image.dispose();
      }
    } finally {
      codec.dispose();
    }
  });

  testWidgets('a cloud verification refusal explains what is missing', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final service = CloudService(
      storage,
      _Sync(),
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    addTearDown(() => unawaited(service.close().then((_) => storage.close())));
    final bytes = Uint8List.fromList([1, 2, 3]);
    final item = await service.importContent(
      name: 'kept.bin',
      size: bytes.length,
      readRange: (offset, length) async =>
          Uint8List.sublistView(bytes, offset, offset + length),
    );
    await storage.deleteStoredFile('mf:${item.contentId}');

    await tester.pumpWidget(
      ProviderScope(
        overrides: [cloudServiceProvider.overrideWithValue(service)],
        child: const MaterialApp(
          locale: Locale('en'),
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: CloudStorageScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('cloud-item-menu-${item.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Verify and repair'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('data needed to verify the local file'),
      findsOneWidget,
    );
    expect(await storage.loadFile(item.contentId!), orderedEquals(bytes));
  });

  testWidgets('leaving the cloud tile aborts a pending document export', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final service = CloudService(
      storage,
      _Sync(),
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    addTearDown(() => unawaited(service.close().then((_) => storage.close())));
    final bytes = Uint8List.fromList([1, 2, 3]);
    final item = await service.importContent(
      name: 'export.bin',
      size: bytes.length,
      readRange: (offset, length) async =>
          Uint8List.sublistView(bytes, offset, offset + length),
    );
    final finish = Completer<void>();
    final calls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    final previousPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
      calls.add(call.method);
      if (call.method == 'finish') await finish.future;
      return call.method == 'open' ? {'id': 'fixture'} : null;
    });
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [cloudServiceProvider.overrideWithValue(service)],
          child: const MaterialApp(
            locale: Locale('en'),
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: CloudStorageScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('cloud-item-menu-${item.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save to a file…'));
      for (var i = 0; i < 60 && !calls.contains('finish'); i++) {
        await tester.pump();
      }
      expect(calls, ['open', 'write', 'finish']);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(calls, ['open', 'write', 'finish', 'abort']);
      finish.complete();
      await tester.pumpAndSettle();
      expect(calls.where((method) => method == 'abort'), hasLength(1));
      expect(tester.takeException(), isNull);
    } finally {
      if (!finish.isCompleted) finish.complete();
      await tester.pumpWidget(const SizedBox.shrink());
      messenger.setMockMethodCallHandler(documentExportChannel, null);
      debugDefaultTargetPlatformOverride = previousPlatform;
    }
  });

  testWidgets('shared-document invite stays explicit and can be rejected', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final cloud = CloudService(
      storage,
      _Sync(),
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    final documentStore = CloudDocumentStore(storage);
    final owner = NodeId(Uint8List(32)..[0] = 9);
    final documentId = NodeId(Uint8List(32)..[0] = 10);
    final root = CloudDocumentRoot(
      documentId: documentId,
      owner: owner,
      ownerPubKey: Uint8List(32),
      kind: CloudDocumentKind.note,
      codec: 'xveil.note.rga.v1',
      epochKeyCommitment: _hexFill(0x11),
      epochEnvelopeHash: _hexFill(0x22),
      controlLogRoot: _hexFill(0x33),
      createdAtMs: 1,
      signature: Uint8List(64),
    );
    await documentStore.savePendingInvite(
      CloudDocumentPendingInvite(
        sender: owner,
        receivedAtMs: 2,
        frame: CloudDocumentFrame(
          kind: CloudDocumentFrameKind.invite,
          root: root,
          controls: const [],
          operations: const [],
          envelopes: const [],
        ),
      ),
    );
    final documents = CloudDocumentReplicationService(
      localNodeId: _Sync().selfId,
      ourCertVersion: 0,
      store: documentStore,
      envelopes: CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: owner),
      ),
      sendFrame: (_, _, _) async {},
      verifyRoot: (_) => true,
      verifyControl: (_) => true,
      verifyOperation: (_) => true,
    );
    addTearDown(() {
      unawaited(documents.close());
      unawaited(cloud.close());
      unawaited(storage.close());
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          cloudServiceProvider.overrideWithValue(cloud),
          cloudDocumentReplicationServiceProvider.overrideWithValue(documents),
        ],
        child: const MaterialApp(
          locale: Locale('ru'),
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: CloudStorageScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Приглашения в общие документы (1)'), findsOneWidget);
    expect(find.textContaining('Приглашение от 09000000'), findsOneWidget);
    expect(await documentStore.load(documentId.hex), isNull);

    await tester.tap(find.text('Отклонить'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Приглашения в общие документы (1)'), findsNothing);
    expect(await documentStore.listPendingInviteIds(), isEmpty);
  });

  testWidgets(
    'conflicting invitation needs explicit revision-bound replacement consent',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'pw', createIfMissing: true);
      final cloud = CloudService(
        storage,
        _Sync(),
        contentReceived: const Stream.empty(),
        integrityChecks: false,
      );
      final owner = NodeId(Uint8List(32)..[0] = 9);
      final root = CloudDocumentRoot(
        documentId: NodeId(Uint8List(32)..[0] = 10),
        owner: owner,
        ownerPubKey: Uint8List(32),
        kind: CloudDocumentKind.note,
        codec: 'xveil.note.rga.v1',
        epochKeyCommitment: _hexFill(0x11),
        epochEnvelopeHash: _hexFill(0x22),
        controlLogRoot: _hexFill(0x33),
        createdAtMs: 1,
        signature: Uint8List(64),
      );
      final documents = _ConflictingInviteService(
        CloudDocumentPendingInvite(
          sender: owner,
          receivedAtMs: 2,
          frame: CloudDocumentFrame(
            kind: CloudDocumentFrameKind.invite,
            root: root,
            controls: const [],
            operations: const [],
            envelopes: const [],
          ),
        ),
      );
      addTearDown(() {
        unawaited(documents.notices.close());
        unawaited(cloud.close());
        unawaited(storage.close());
      });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            cloudServiceProvider.overrideWithValue(cloud),
            cloudDocumentReplicationServiceProvider.overrideWithValue(
              documents,
            ),
          ],
          child: const MaterialApp(
            locale: Locale('ru'),
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: CloudStorageScreen(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('Принять'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Заменить локальную версию?'), findsOneWidget);
      expect(documents.approved, isEmpty);
      await tester.tap(find.text('Отмена'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(documents.approved, isEmpty);
      expect(find.text('Приглашения в общие документы (1)'), findsOneWidget);
      await tester.tap(find.text('Принять'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('Заменить локальную версию'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(documents.approved, [documents.conflict]);
      expect(find.text('Приглашения в общие документы (1)'), findsNothing);
    },
  );

  testWidgets('owner creates a shared document and manages ACL through UI', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final sync = _Sync();
    final peer = NodeId(Uint8List(32)..[0] = 8);
    await storage.upsertContact(
      Contact(nodeId: peer, name: 'Alice', status: ContactStatus.accepted),
    );
    final cloud = CloudService(
      storage,
      sync,
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    final sent = <String>[];
    final documents = CloudDocumentReplicationService(
      localNodeId: sync.selfId,
      ourCertVersion: 0,
      store: CloudDocumentStore(storage),
      envelopes: CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: sync.selfId),
      ),
      sendFrame: (_, _, frame) async => sent.add(frame),
      signer: _DocumentSigner(sync.selfId),
      acceptedContact: (candidate) async => candidate == peer,
      verifyRoot: (_) => true,
      verifyControl: (_) => true,
      verifyOperation: (_) => true,
    );
    addTearDown(() {
      unawaited(documents.close());
      unawaited(cloud.close());
      unawaited(storage.close());
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          cloudServiceProvider.overrideWithValue(cloud),
          cloudDocumentReplicationServiceProvider.overrideWithValue(documents),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: CloudStorageScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.text('Add to cloud'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New shared document'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Note'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alice'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Editor'));
    await tester.pumpAndSettle();

    expect(sent, hasLength(1));
    expect(find.text('Shared documents (1)'), findsOneWidget);
    await tester.tap(find.text('Shared documents (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Shared Note').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cloud-rich-editor')), findsOneWidget);
    expect(find.byKey(const ValueKey('cloud-rich-close')), findsOneWidget);
    expect(
      find.byType(BottomSheet),
      findsNothing,
      reason: 'a collaborative editor is a full screen, not a modal sheet',
    );
    final richField = find.byKey(const ValueKey('cloud-rich-editor'));
    final richController = tester.widget<TextField>(richField).controller!;
    expect(
      richController
          .buildTextSpan(
            context: tester.element(richField),
            style: null,
            withComposing: false,
          )
          .style
          ?.color,
      isNotNull,
      reason: 'custom rich spans must inherit a visible theme color',
    );
    await tester.enterText(richField, 'Shared text');
    await tester.pump();
    expect(tester.widget<TextField>(richField).controller!.text, 'Shared text');
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('cloud-rich-save')))
          .onPressed,
      isNotNull,
    );
    tester
        .widget<TextField>(find.byKey(const ValueKey('cloud-rich-editor')))
        .controller!
        .selection = const TextSelection(
      baseOffset: 0,
      extentOffset: 6,
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('cloud-rich-bold')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('cloud-rich-save')));
    await tester.pumpAndSettle();
    final rich = (await documents.loadRichText(
      (await documents.listDocuments()).single.root.documentId.hex,
    ))!.snapshot;
    expect(rich.text, 'Shared text');
    expect(rich.atoms.take(6).every((atom) => atom.style.bold), isTrue);
    expect(rich.atoms.skip(6).every((atom) => !atom.style.bold), isTrue);
    sent.clear();
    await tester.tap(find.byKey(const ValueKey('cloud-rich-manage')));
    await tester.pumpAndSettle();
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Editor'), findsOneWidget);

    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Resend invitation'));
    await tester.pumpAndSettle();
    expect(sent, hasLength(1));

    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Viewer'));
    await tester.pumpAndSettle();
    var view = (await documents.listDocuments()).single;
    expect(view.currentEpoch, 2);
    expect(view.members[peer.hex], CloudDocumentRole.viewer);

    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Revoke access'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Revoke access'));
    await tester.pumpAndSettle();
    view = (await documents.listDocuments()).single;
    expect(view.currentEpoch, 3);
    expect(view.members.containsKey(peer.hex), isFalse);

    await tester.tap(
      find.widgetWithText(OutlinedButton, 'Rotate encryption key'),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(FilledButton, 'Rotate encryption key'),
    );
    await tester.pumpAndSettle();
    expect((await documents.listDocuments()).single.currentEpoch, 4);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Compact history'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Ask current editors to confirm'),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Compact history'));
    await tester.pumpAndSettle();
    expect((await documents.listDocuments()).single.root.generation, 1);
    semantics.dispose();
  });

  testWidgets('shared editor header stays readable in narrow Russian layout', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final self = NodeId(Uint8List(32)..[0] = 4);
    final documents = CloudDocumentReplicationService(
      localNodeId: self,
      ourCertVersion: 0,
      store: CloudDocumentStore(storage),
      envelopes: CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: self),
      ),
      sendFrame: (_, _, _) async {},
      signer: _DocumentSigner(self),
      verifyRoot: (_) => true,
      verifyControl: (_) => true,
      verifyOperation: (_) => true,
    );
    final documentId = (await documents.createDocument())!.documentId;
    addTearDown(() {
      unawaited(documents.close());
      unawaited(storage.close());
    });

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        home: Scaffold(
          body: CloudSharedDocumentEditor(
            service: documents,
            documentId: documentId,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Общая заметка'), findsOneWidget);
    expect(
      find.text('Совместное редактирование с шифрованием'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('cloud-rich-block')), findsOneWidget);
    expect(
      tester
          .getBottomLeft(find.text('Совместное редактирование с шифрованием'))
          .dy,
      lessThan(
        tester.getTopLeft(find.byKey(const ValueKey('cloud-rich-bold'))).dy,
      ),
      reason: 'the wrapped Russian subtitle must end above the toolbar',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('shared collection editors create tasks and calendar events', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final self = NodeId(Uint8List(32)..[0] = 5);
    final documents = CloudDocumentReplicationService(
      localNodeId: self,
      ourCertVersion: 0,
      store: CloudDocumentStore(storage),
      envelopes: CloudDocumentEnvelopeService(
        LoopbackMailboxCrypto(senderForOpen: self),
      ),
      sendFrame: (_, _, _) async {},
      signer: _DocumentSigner(self),
      verifyRoot: (_) => true,
      verifyControl: (_) => true,
      verifyOperation: (_) => true,
    );
    final documentId = (await documents.createDocument(
      kind: CloudDocumentKind.taskList,
      codec: cloudTaskListCodecV1,
    ))!.documentId;
    addTearDown(() {
      unawaited(documents.close());
      unawaited(storage.close());
    });

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        home: Scaffold(
          body: CloudCollectionEditor(
            service: documents,
            documentId: documentId,
          ),
        ),
      ),
    );
    await _pumpUntilFound(tester, find.text('Общие задачи'));
    expect(find.text('Общие задачи'), findsOneWidget);
    expect(find.text('Задач пока нет'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('cloud-task-add')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('cloud-task-title')),
      'Проверить CRDT',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Сохранить'));
    await tester.pumpAndSettle();
    expect(find.text('Проверить CRDT'), findsOneWidget);
    var state = (await documents.loadCollection(documentId))!;
    expect(state.tasks.single.completed, isFalse);

    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    state = (await documents.loadCollection(documentId))!;
    expect(state.tasks.single.completed, isTrue);
    tester
        .state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger))
        .clearSnackBars();
    await tester.pumpAndSettle();

    final calendarId = (await documents.createDocument(
      kind: CloudDocumentKind.calendar,
      codec: cloudCalendarCodecV1,
    ))!.documentId;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        home: Scaffold(
          body: CloudCollectionEditor(
            service: documents,
            documentId: calendarId,
          ),
        ),
      ),
    );
    await _pumpUntilFound(tester, find.text('Общий календарь'));
    expect(find.text('Общий календарь'), findsOneWidget);
    final addEvent = find.byKey(const ValueKey('cloud-event-add'));
    await tester.ensureVisible(addEvent);
    await tester.tap(addEvent);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('cloud-event-title')),
      'Встреча',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Сохранить'));
    await tester.pumpAndSettle();
    expect(find.text('Встреча'), findsOneWidget);
    final calendar = (await documents.loadCollection(calendarId))!;
    expect(calendar.events.single.title, 'Встреча');
    expect(
      calendar.events.single.endAtMs,
      greaterThan(calendar.events.single.startAtMs),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('personal cloud note opens, edits, and saves through the UI', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final service = CloudService(
      storage,
      _Sync(),
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(1000),
      newId: () => 'note_1',
      integrityChecks: false,
    );
    addTearDown(() {
      unawaited(service.close());
      unawaited(storage.close());
    });
    await service.saveTextNote(title: 'Private note', body: 'first body');

    await tester.pumpWidget(
      ProviderScope(
        overrides: [cloudServiceProvider.overrideWithValue(service)],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: CloudStorageScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Private note'), findsOneWidget);
    expect(find.byIcon(Icons.note_outlined), findsOneWidget);

    await tester.tap(find.text('Private note'));
    await _pumpTransition(tester);
    expect(find.text('Edit note'), findsOneWidget);
    expect(find.text('first body'), findsOneWidget);
    await tester.enterText(find.byType(TextField).at(0), 'Updated note');
    await tester.enterText(find.byType(TextField).at(1), 'second body');
    await tester.tap(find.text('Save'));
    await _pumpTransition(tester);

    expect(find.text('Updated note'), findsOneWidget);
    final updated = (await service.listItems()).single;
    expect(updated.revision, 2);
    expect(await service.loadTextNote(updated), 'second body');
  });

  testWidgets('cancelling a note conflict keeps the merge choice on retry', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    var clock = 2000;
    final service = CloudService(
      storage,
      _Sync(),
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      newId: () => 'note_conflict',
      integrityChecks: false,
    );
    addTearDown(() {
      unawaited(service.close());
      unawaited(storage.close());
    });
    final original = await service.saveTextNote(
      title: 'Conflict note',
      body: 'v1',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [cloudServiceProvider.overrideWithValue(service)],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: CloudStorageScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('Conflict note'));
    await _pumpTransition(tester);

    final remote = await service.saveTextNote(
      itemId: original.id,
      expectedRevision: original.revision,
      expectedContentId: original.contentId,
      title: 'Conflict note',
      body: 'remote v2',
    );
    await tester.enterText(find.byType(TextField).at(1), 'local draft');
    await tester.tap(find.text('Save'));
    await _pumpTransition(tester);

    expect(find.text('This note changed on another device'), findsOneWidget);
    expect(find.textContaining('remote v2'), findsOneWidget);
    expect(find.text('local draft'), findsWidgets);

    await tester.binding.handlePopRoute();
    await _pumpTransition(tester);
    expect(
      await service.loadTextNote((await service.listItems()).single),
      'remote v2',
    );
    expect(find.text('local draft'), findsOneWidget);
    await tester.tap(find.text('Save'));
    await _pumpTransition(tester);
    expect(find.textContaining('remote v2'), findsOneWidget);

    await service.saveTextNote(
      itemId: remote.id,
      expectedRevision: remote.revision,
      expectedContentId: remote.contentId,
      title: 'Conflict note',
      body: 'remote v3',
    );
    await tester.tap(find.text('Save merged version'));
    await _pumpTransition(tester);
    expect(find.textContaining('remote v3'), findsOneWidget);
    expect(
      await service.loadTextNote((await service.listItems()).single),
      'remote v3',
    );
    await tester.tap(find.text('Save merged version'));
    await _pumpTransition(tester);

    final merged = (await service.listItems()).single;
    expect(merged.revision, 4);
    expect(await service.loadTextNote(merged), 'local draft');
  });

  testWidgets('offline note branches are visible, reviewable, and mergeable', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final sync = _Sync();
    var clock = 5000;
    final service = CloudService(
      storage,
      sync,
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      newId: () => 'branch_ui',
      integrityChecks: false,
    );
    addTearDown(() {
      unawaited(service.close());
      unawaited(storage.close());
    });
    final root = await service.saveTextNote(title: 'Branch UI', body: 'root');
    final left = await service.saveTextNote(
      itemId: root.id,
      expectedRevision: root.revision,
      expectedContentId: root.contentId,
      title: 'Branch UI',
      body: 'left branch',
    );
    final rightBytes = Uint8List.fromList(utf8.encode('right branch'));
    final rightManifest = ContentManifest.fromBytes('Branch UI', rightBytes);
    await storage.storeFile(rightManifest.contentId, rightBytes);
    await storage.storeFile(
      'mf:${rightManifest.contentId}',
      Uint8List.fromList(utf8.encode(jsonEncode(rightManifest.toJson()))),
    );
    sync.inject(
      CloudItem(
        id: root.id,
        kind: CloudItemKind.note,
        name: 'Branch UI',
        contentId: rightManifest.contentId,
        size: rightBytes.length,
        mime: 'text/plain; charset=utf-8',
        createdAtMs: root.createdAtMs,
        modifiedAtMs: left.modifiedAtMs + 100,
        revision: 2,
        deleted: false,
        parentContentIds: [root.contentId!],
      ),
      NodeId(Uint8List(32)..[0] = 8),
    );
    await tester.pump(const Duration(milliseconds: 400));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [cloudServiceProvider.overrideWithValue(service)],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: CloudStorageScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('2 offline versions'), findsOneWidget);

    await tester.tap(find.text('Branch UI'));
    await _pumpTransition(tester);
    expect(find.text('Review versions'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'unpublished draft');
    final draftInVersionPreview = find.byWidgetPredicate(
      (widget) =>
          widget is SelectableText &&
          (widget.data?.contains('unpublished draft') ?? false),
    );
    await tester.tap(find.text('Review versions'));
    await _pumpTransition(tester);
    final originalCloudVersion = find.textContaining('right branch');
    final showedOriginalCloudVersion =
        originalCloudVersion.evaluate().isNotEmpty;
    final showedDraftAsCloudVersion = draftInVersionPreview.evaluate().isNotEmpty;
    await tester.binding.handlePopRoute();
    await _pumpTransition(tester);

    final beforeRemoteEdit = (await service.listItems()).single;
    await service.saveTextNote(
      itemId: beforeRemoteEdit.id,
      expectedRevision: beforeRemoteEdit.revision,
      expectedContentId: beforeRemoteEdit.contentId,
      title: 'Branch UI',
      body: 'updated right branch',
    );
    await tester.tap(find.text('Review versions'));
    await _pumpTransition(tester);
    expect(find.textContaining('left branch'), findsOneWidget);
    expect(find.textContaining('updated right branch'), findsOneWidget);
    expect(find.text('unpublished draft'), findsWidgets);
    expect(draftInVersionPreview, findsNothing);
    expect(showedOriginalCloudVersion, isTrue);
    expect(showedDraftAsCloudVersion, isFalse);
    await tester.tap(find.text('Use cloud version'));
    await _pumpTransition(tester);
    expect(find.text('updated right branch'), findsOneWidget);
    expect(find.textContaining('Merge prepared'), findsWidgets);

    await tester.tap(find.text('Review versions'));
    await _pumpTransition(tester);
    await tester.enterText(find.byType(TextField).last, 'merged in UI');
    await tester.tap(find.text('Save merged version'));
    await _pumpTransition(tester);
    expect(find.textContaining('Merge prepared'), findsWidgets);
    await tester.tap(find.text('Save'));
    await _pumpTransition(tester);

    final merged = (await service.listItems()).single;
    expect(merged.revision, 4);
    expect(service.noteHeads(merged), hasLength(1));
    expect(await service.loadTextNote(merged), 'merged in UI');
  });

  testWidgets('folders: create, enter, move, and delete keep documents safe', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    var clock = 9000;
    final ids = ['note_ui', 'folder_ui'].iterator;
    final service = CloudService(
      storage,
      _Sync(),
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      newId: () {
        ids.moveNext();
        return ids.current;
      },
      integrityChecks: false,
    );
    addTearDown(() {
      unawaited(service.close());
      unawaited(storage.close());
    });
    await service.saveTextNote(title: 'Rooted note', body: 'text');

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          cloudServiceProvider.overrideWithValue(service),
          storageProvider.overrideWithValue(storage),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: CloudStorageScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Rooted note'), findsOneWidget);

    // Create a folder through the add menu.
    await tester.tap(find.text('Add to cloud'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New folder'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('cloud-folder-name')),
      'Docs',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Create'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('cloud-folder-folder_ui')),
      findsOneWidget,
    );
    expect(find.text('empty'), findsOneWidget);

    // Move the note into the folder from its context menu.
    await tester.tap(
      find.descendant(
        of: find.widgetWithText(ListTile, 'Rooted note'),
        matching: find.byIcon(Icons.more_vert),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move to folder'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud-move-folder_ui')));
    await tester.pumpAndSettle();
    expect(find.text('Rooted note'), findsNothing);
    expect(find.text('1 item'), findsOneWidget);
    final moved = (await service.listItems()).single;
    expect(moved.folderId, 'folder_ui');
    expect(moved.revision, 1, reason: 'a move is metadata-only');

    // Enter the folder; the note is inside and back returns to the root.
    await tester.tap(find.byKey(const ValueKey('cloud-folder-folder_ui')));
    await tester.pumpAndSettle();
    // The name shows in the AppBar title and in the breadcrumb row.
    expect(find.text('Docs'), findsWidgets);
    expect(find.text('Rooted note'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Personal cloud'), findsOneWidget);

    // Deleting the folder reassigns the note to the root, losing nothing.
    await tester.tap(find.byKey(const ValueKey('cloud-folder-menu-folder_ui')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete folder'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Delete folder "Docs"?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete folder'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cloud-folder-folder_ui')), findsNothing);
    expect(find.text('Rooted note'), findsOneWidget);
    final survived = (await service.listItems()).single;
    expect(survived.deleted, isFalse);
    expect(service.effectiveFolderId(survived), isNull);
  });

  testWidgets('nested folders: breadcrumbs, up-navigation and folder moves', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    var clock = 11000;
    final ids = ['fa', 'fb'].iterator;
    final service = CloudService(
      storage,
      _Sync(),
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      newId: () {
        ids.moveNext();
        return ids.current;
      },
      integrityChecks: false,
    );
    addTearDown(() {
      unawaited(service.close());
      unawaited(storage.close());
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [cloudServiceProvider.overrideWithValue(service)],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: CloudStorageScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // Root folder Alpha, then Beta created INSIDE Alpha.
    await tester.tap(find.text('Add to cloud'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New folder'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('cloud-folder-name')),
      'Alpha',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Create'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud-folder-fa')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add to cloud'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New folder'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('cloud-folder-name')),
      'Beta',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Create'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('cloud-folder-fb')),
      findsOneWidget,
      reason: 'the child folder lists inside its parent',
    );

    // Enter Beta: breadcrumbs show the full path; back goes UP, not to root.
    await tester.tap(find.byKey(const ValueKey('cloud-folder-fb')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cloud-breadcrumbs')), findsOneWidget);
    expect(find.text('Storage'), findsOneWidget);
    expect(find.text('Alpha'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('cloud-folder-fb')),
      findsOneWidget,
      reason: 'back from Beta lands in Alpha, not at the root',
    );

    // Move Beta to the root through its menu.
    await tester.tap(find.byKey(const ValueKey('cloud-folder-menu-fb')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move folder'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud-folder-move-root')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('cloud-folder-fb')),
      findsNothing,
      reason: 'Beta left Alpha',
    );
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('cloud-folder-fb')),
      findsOneWidget,
      reason: 'Beta now lives at the root',
    );
    final parents = service.effectiveFolderParents();
    expect(parents['fb'], isNull);
    expect(parents['fa'], isNull);
  });

  testWidgets('received folder link screen lists files and downloads one', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final network = _CapNetwork();

    // Owner side: a folder with one downloaded file, hosted as a bearer share.
    final ownerStorage = FakeHvContainer().storage();
    await ownerStorage.open(password: 'o', createIfMissing: true);
    final bytes = Uint8List.fromList(List.generate(600, (i) => (i * 7) & 0xff));
    final manifest = ContentManifest.fromBytes(
      'shared.bin',
      bytes,
      pieceSize: 256,
    );
    await ownerStorage.storeFile(manifest.contentId, bytes);
    await ownerStorage.storeFile(
      'mf:${manifest.contentId}',
      Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
    );
    final owner = CloudCapabilityService(
      ownerStorage,
      network,
      now: () => DateTime(2030),
      random: _CapRandom(1),
      folderClientTimeout: const Duration(milliseconds: 400),
    );
    final share = await owner.createFolderShare(
      folderId: 'shared-folder',
      folderName: 'Shared',
      entries: [
        CloudFolderListingEntry.file(name: 'shared.bin', manifest: manifest),
      ],
    );

    // Downloader side: an empty cloud + capability service over the same net.
    final downloaderStorage = FakeHvContainer().storage();
    await downloaderStorage.open(password: 'd', createIfMissing: true);
    final downloaderCloud = CloudService(
      downloaderStorage,
      _Sync(),
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    final downloaderCaps = CloudCapabilityService(
      downloaderStorage,
      network,
      now: () => DateTime(2030),
      random: _CapRandom(99),
      folderClientTimeout: const Duration(milliseconds: 400),
    );
    addTearDown(() {
      unawaited(owner.close());
      unawaited(downloaderCaps.close());
      unawaited(downloaderCloud.close());
      unawaited(ownerStorage.close());
      unawaited(downloaderStorage.close());
    });

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        home: CloudReceivedFolderScreen(
          capabilities: downloaderCaps,
          cloud: downloaderCloud,
          link: share.link,
        ),
      ),
    );
    // Let crypto futures outside the widget test's clock and frame callbacks
    // complete in turn. The listing may run several rounds of both.
    Future<void> waitFor(Finder finder) async {
      final elapsed = Stopwatch()..start();
      while (finder.evaluate().isEmpty &&
          elapsed.elapsed < const Duration(seconds: 2)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      expect(finder, findsOneWidget);
    }

    await waitFor(find.text('Shared'));
    expect(find.text('shared.bin'), findsOneWidget);

    await tester.tap(
      find.byKey(ValueKey('cloud-folder-file-${manifest.contentId}')),
    );
    await tester.pump();
    await waitFor(find.byIcon(Icons.cloud_done));
    // The file is now in the downloader's cloud index.
    final items = await downloaderCloud.listItems();
    expect(items.single.contentId, manifest.contentId);
    expect(await downloaderStorage.hasFile(manifest.contentId), isTrue);
  });

  testWidgets('personal cloud renders imported file and replication controls', (
    tester,
  ) async {
    final storage = _CloudIndexWriteFailure();
    await storage.open(password: 'pw', createIfMissing: true);
    final service = CloudService(
      storage,
      _Sync(),
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(1000),
      newId: () => 'file_1',
      integrityChecks: false,
    );
    final bytes = Uint8List.fromList([1, 2, 3, 4]);
    await service.importContent(
      name: 'proof.bin',
      size: bytes.length,
      readRange: (offset, length) async =>
          Uint8List.fromList(bytes.sublist(offset, offset + length)),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [cloudServiceProvider.overrideWithValue(service)],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: CloudStorageScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Personal cloud'), findsOneWidget);
    expect(find.text('proof.bin'), findsOneWidget);
    expect(
      find.text('4 B · on this device · 1 verified copy · single copy'),
      findsOneWidget,
      reason: 'a local file with fewer than two replicas warns inline',
    );
    expect(find.textContaining('1 verified copy'), findsOneWidget);
    // The replication mode and the integrity check are no longer standing on
    // the file list: the mode is a once-made setting and lives in cloud
    // settings, the check is a named entry in the one menu. Both are still one
    // gesture away, and both are now named rather than drawn.
    expect(
      find.text('Index only'),
      findsNothing,
      reason: 'a storage policy does not belong above the files',
    );
    await openCloudMenu(tester);
    expect(find.text('Verify and repair'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cloud-settings')));
    await tester.pumpAndSettle();
    expect(find.text('Index only'), findsOneWidget);
    final dropdown = find.byType(DropdownButton<CloudReplicationMode>);
    Future<void> selectMode() async {
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Selected').last);
      await tester.pumpAndSettle();
    }

    storage
      ..refusedKey = 'cloud.profile.v1'
      ..refuseNext = true;
    await selectMode();
    expect(service.profile.mode, CloudReplicationMode.indexOnly);
    expect(find.textContaining('No space left on device'), findsOneWidget);
    await selectMode();
    expect(service.profile.mode, CloudReplicationMode.selected);
    expect(find.textContaining('No space left on device'), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(PopupMenuButton<String>).first);
    await tester.pumpAndSettle();
    expect(find.text('Share with contact'), findsOneWidget);
    await tester.tap(find.text('Share with contact'));
    await tester.pumpAndSettle();
    expect(find.text('No accepted contacts to share with'), findsOneWidget);
  });

  testWidgets('retry opens the existing cloud after a startup refusal', (
    tester,
  ) async {
    final storage = _CloudIndexWriteFailure();
    await storage.open(password: 'pw', createIfMissing: true);
    final service = CloudService(
      storage,
      _Sync(),
      contentReceived: const Stream.empty(),
      integrityChecks: false,
    );
    addTearDown(() {
      unawaited(service.close());
      unawaited(storage.close());
    });
    const folder = CloudFolder(
      id: 'existing-folder',
      name: 'Existing folder',
      createdAtMs: 1,
      modifiedAtMs: 1,
      revision: 1,
      deleted: false,
    );
    final note = CloudItem(
      id: 'existing-note',
      name: 'Existing note',
      kind: CloudItemKind.note,
      contentId: 'a' * 64,
      size: 8,
      createdAtMs: 1,
      modifiedAtMs: 1,
      revision: 1,
      deleted: false,
      folderId: folder.id,
    );
    await writeMaterializedView(
      storage,
      'cloud.index.v1',
      jsonEncode([folder.toEvent().toBody(), note.toEvent().toBody()]),
    );
    storage.refuseNext = true;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [cloudServiceProvider.overrideWithValue(service)],
        retry: (_, _) => null,
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: CloudStorageScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Could not load the cloud index'), findsOneWidget);
    expect(find.textContaining('No space left on device'), findsOneWidget);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Try again'));
    await tester.pumpAndSettle();
    expect(find.text('Could not load the cloud index'), findsNothing);
    await tester.tap(find.byKey(ValueKey('cloud-folder-${folder.id}')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cloud-breadcrumbs')), findsOneWidget);
    expect(find.text('Existing note'), findsOneWidget);
  });

  testWidgets('delete and restore can be retried after a failed write', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = _CloudIndexWriteFailure();
    await storage.open(password: 'pw', createIfMissing: true);
    var clock = 21000;
    final service = CloudService(
      storage,
      _Sync(),
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      newId: () => 'trash_ui',
      integrityChecks: false,
    );
    addTearDown(() {
      unawaited(service.close());
      unawaited(storage.close());
    });
    final bytes = Uint8List.fromList(List.filled(16, 7));
    await service.importContent(
      name: 'oops.bin',
      size: bytes.length,
      readRange: (offset, length) async =>
          Uint8List.sublistView(bytes, offset, offset + length),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [cloudServiceProvider.overrideWithValue(service)],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: CloudStorageScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    Future<void> delete() async {
      await tester.tap(find.byType(PopupMenuButton<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
    }

    storage.refuseNext = true;
    await delete();
    expect(find.text('oops.bin'), findsOneWidget);
    expect(find.textContaining('No space left on device'), findsOneWidget);
    expect(await service.trashedItems(), isEmpty);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    await delete();
    expect(find.text('oops.bin'), findsNothing);
    expect(await service.listItems(), isEmpty);

    await openCloudMenu(tester);
    await tester.tap(find.byKey(const ValueKey('cloud-trash')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cloud-trash-dialog')), findsOneWidget);
    expect(find.text('oops.bin'), findsOneWidget);

    final restore = find.byKey(const ValueKey('cloud-trash-restore-trash_ui'));
    storage.refuseNext = true;
    await tester.tap(restore);
    await tester.pumpAndSettle();
    expect(restore, findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('cloud-trash-dialog')),
        matching: find.textContaining('No space left on device'),
      ),
      findsOneWidget,
    );
    expect(await service.listItems(), isEmpty);
    await tester.tap(restore);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('cloud-trash-restore-trash_ui')),
      findsNothing,
      reason: 'a restored row must leave the trash it was restored from',
    );
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    // The point of the feature: the row the user deleted is back in the list,
    // still pointing at its bytes.
    expect(find.text('oops.bin'), findsOneWidget);
    final restored = (await service.listItems()).single;
    expect(restored.name, 'oops.bin');
    expect(await service.readContentRange(restored, 0, bytes.length), bytes);

    // And delete-forever really does empty it.
    await delete();
    await openCloudMenu(tester);
    await tester.tap(find.byKey(const ValueKey('cloud-trash')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud-trash-empty')));
    await tester.pumpAndSettle();
    expect(find.text('The trash is empty'), findsOneWidget);
    expect(await service.trashedItems(), isEmpty);
  });

  testWidgets('file rename flows through its context menu dialog', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = _CloudIndexWriteFailure();
    await storage.open(password: 'pw', createIfMissing: true);
    var clock = 13000;
    final service = CloudService(
      storage,
      _Sync(),
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      newId: () => 'rename_ui',
      integrityChecks: false,
    );
    addTearDown(() {
      unawaited(service.close());
      unawaited(storage.close());
    });
    final bytes = Uint8List.fromList(List.filled(16, 3));
    final imported = await service.importContent(
      name: 'draft.bin',
      size: bytes.length,
      readRange: (offset, length) async =>
          Uint8List.sublistView(bytes, offset, offset + length),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [cloudServiceProvider.overrideWithValue(service)],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: CloudStorageScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    Future<void> rename() async {
      await tester.tap(find.byType(PopupMenuButton<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rename'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('cloud-folder-name')),
        'final.bin',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Rename'));
      await tester.pumpAndSettle();
    }

    storage.refuseNext = true;
    await rename();
    expect(find.text('draft.bin'), findsOneWidget);
    expect(find.textContaining('No space left on device'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await rename();

    expect(find.text('final.bin'), findsOneWidget);
    expect(find.text('draft.bin'), findsNothing);
    final renamed = (await service.listItems()).single;
    expect(renamed.name, 'final.bin');
    expect(renamed.revision, imported.revision);
    expect(renamed.contentId, imported.contentId);
  });

  testWidgets('search filters the subtree and shows flat results with paths', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    var clock = 14000;
    final ids = ['fd1', 'nb', 'na'].iterator;
    final service = CloudService(
      storage,
      _Sync(),
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      newId: () {
        ids.moveNext();
        return ids.current;
      },
      integrityChecks: false,
    );
    addTearDown(() {
      unawaited(service.close());
      unawaited(storage.close());
    });
    final folder = await service.createFolder('Docs');
    await service.saveTextNote(
      title: 'Beta report',
      body: 'x',
      folderId: folder.id,
    );
    await service.saveTextNote(title: 'Alpha note', body: 'y');

    await tester.pumpWidget(
      ProviderScope(
        overrides: [cloudServiceProvider.overrideWithValue(service)],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: CloudStorageScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Alpha note'), findsOneWidget);
    expect(
      find.text('Beta report'),
      findsNothing,
      reason: 'the note lives inside the folder, not at the root',
    );

    // A deep match surfaces from inside the folder with its path label.
    await tester.tap(find.byKey(const ValueKey('cloud-search')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('cloud-search-field')),
      'beta',
    );
    await tester.pump();
    expect(find.text('Beta report'), findsOneWidget);
    expect(find.text('Alpha note'), findsNothing);
    expect(find.textContaining('Storage / Docs'), findsOneWidget);

    // A folder matches by name; tapping it opens the folder and ends search.
    await tester.enterText(
      find.byKey(const ValueKey('cloud-search-field')),
      'doc',
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('cloud-search-folder-fd1')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('cloud-search-folder-fd1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cloud-search-field')), findsNothing);
    expect(find.text('Docs'), findsWidgets);
    expect(find.text('Beta report'), findsOneWidget);

    // No matches renders an explicit empty state.
    await tester.tap(find.byKey(const ValueKey('cloud-search')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('cloud-search-field')),
      'zzz',
    );
    await tester.pump();
    expect(find.text('Nothing found'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cloud-search-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cloud-search-field')), findsNothing);
  });

  testWidgets('sort toggle reorders documents by name, date, and size', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    var clock = 15000;
    final ids = ['s1', 's2', 's3'].iterator;
    final service = CloudService(
      storage,
      _Sync(),
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      newId: () {
        ids.moveNext();
        return ids.current;
      },
      integrityChecks: false,
    );
    addTearDown(() {
      unawaited(service.close());
      unawaited(storage.close());
    });
    Future<void> import(String name, int size) async {
      final bytes = Uint8List.fromList(
        List.generate(size, (index) => (index * 7 + name.length) & 0xff),
      );
      await service.importContent(
        name: name,
        size: size,
        readRange: (offset, length) async =>
            Uint8List.sublistView(bytes, offset, offset + length),
      );
    }

    await import('apple.bin', 50);
    await import('zebra.bin', 3000);
    await import('mango.bin', 10);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [cloudServiceProvider.overrideWithValue(service)],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: CloudStorageScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    List<String> visibleOrder() {
      final entries = <(double, String)>[
        for (final name in const ['apple.bin', 'zebra.bin', 'mango.bin'])
          (tester.getTopLeft(find.text(name)).dy, name),
      ];
      entries.sort((a, b) => a.$1.compareTo(b.$1));
      return [for (final entry in entries) entry.$2];
    }

    expect(visibleOrder(), [
      'mango.bin',
      'zebra.bin',
      'apple.bin',
    ], reason: 'newest-first is the default ordering');

    await openCloudMenu(tester);
    await tester.tap(find.byKey(const ValueKey('cloud-sort-name')));
    await tester.pumpAndSettle();
    expect(visibleOrder(), ['apple.bin', 'mango.bin', 'zebra.bin']);

    await openCloudMenu(tester);
    await tester.tap(find.byKey(const ValueKey('cloud-sort-size')));
    await tester.pumpAndSettle();
    expect(visibleOrder(), ['zebra.bin', 'apple.bin', 'mango.bin']);

    await openCloudMenu(tester);
    await tester.tap(find.byKey(const ValueKey('cloud-sort-date')));
    await tester.pumpAndSettle();
    expect(visibleOrder(), ['mango.bin', 'zebra.bin', 'apple.bin']);
  });

  testWidgets('long-press selection supports bulk move and bulk delete', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = _CloudIndexWriteFailure();
    await storage.open(password: 'pw', createIfMissing: true);
    var clock = 16000;
    final ids = ['bulk_folder', 'na', 'nb'].iterator;
    final service = CloudService(
      storage,
      _Sync(),
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      newId: () {
        ids.moveNext();
        return ids.current;
      },
      integrityChecks: false,
    );
    addTearDown(() {
      unawaited(service.close());
      unawaited(storage.close());
    });
    await service.createFolder('Docs');
    await service.saveTextNote(title: 'Note A', body: 'a');
    await service.saveTextNote(title: 'Note B', body: 'b');

    await tester.pumpWidget(
      ProviderScope(
        overrides: [cloudServiceProvider.overrideWithValue(service)],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: CloudStorageScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // Long-press enters selection; a tap on the second row extends it.
    await tester.longPress(find.text('Note A'));
    await tester.pump();
    expect(find.text('1 selected'), findsOneWidget);
    expect(find.byType(Checkbox), findsNWidgets(2));
    await tester.tap(find.text('Note B'));
    await tester.pump();
    expect(find.text('2 selected'), findsOneWidget);

    // Bulk move: both documents land in the picked folder.
    await tester.tap(find.byKey(const ValueKey('cloud-bulk-move')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud-bulk-move-bulk_folder')));
    await tester.pumpAndSettle();
    expect(find.byType(Checkbox), findsNothing, reason: 'selection mode ends');
    final moved = await service.listItems();
    expect(moved, hasLength(2));
    expect(moved.map((item) => item.folderId), everyElement('bulk_folder'));
    expect(find.text('2 items'), findsOneWidget);

    // Bulk delete inside the folder: one confirm carries the count.
    await tester.tap(find.byKey(const ValueKey('cloud-folder-bulk_folder')));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('Note A'));
    await tester.pump();
    await tester.tap(find.text('Note B'));
    await tester.pump();
    expect(find.text('2 selected'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cloud-bulk-delete')));
    await tester.pumpAndSettle();
    expect(find.text('Delete 2 items from your cloud?'), findsOneWidget);
    storage.refuseNext = true;
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(await service.listItems().then((items) => items.single.id), 'na');
    expect(find.text('1 selected'), findsOneWidget);
    expect(find.textContaining('No space left on device'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('cloud-bulk-delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(await service.listItems(), isEmpty);
    expect(find.byType(Checkbox), findsNothing);
  });

  testWidgets('an empty folder offers creating a note or file inside it', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    var clock = 17000;
    final ids = ['ef', 'note_ef'].iterator;
    final service = CloudService(
      storage,
      _Sync(),
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(clock++),
      newId: () {
        ids.moveNext();
        return ids.current;
      },
      integrityChecks: false,
    );
    addTearDown(() {
      unawaited(service.close());
      unawaited(storage.close());
    });
    await service.createFolder('Inbox');

    await tester.pumpWidget(
      ProviderScope(
        overrides: [cloudServiceProvider.overrideWithValue(service)],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: CloudStorageScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.byKey(const ValueKey('cloud-folder-ef')));
    await tester.pumpAndSettle();

    expect(find.text('This folder is empty'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'New note'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Add file'), findsOneWidget);

    // The shortcut creates the note in the CURRENT folder.
    await tester.tap(find.widgetWithText(FilledButton, 'New note'));
    await _pumpTransition(tester);
    await tester.enterText(find.byType(TextField).at(0), 'Folder note');
    await tester.enterText(find.byType(TextField).at(1), 'body');
    await tester.tap(find.text('Save'));
    await _pumpTransition(tester);

    expect(find.text('Folder note'), findsOneWidget);
    final created = (await service.listItems()).single;
    expect(created.folderId, 'ef');
    expect(
      find.textContaining('single copy'),
      findsNothing,
      reason: 'the single-copy warning applies to files, not notes',
    );
  });

  testWidgets('a file with a preview shows it instead of the cloud icon', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final service = CloudService(
      storage,
      _Sync(),
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(1000),
      newId: () => 'pic_1',
      integrityChecks: false,
    );
    addTearDown(() {
      unawaited(service.close());
      unawaited(storage.close());
    });

    // A real 1x1 PNG: the row must actually decode it, not merely hold bytes.
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmM'
      'IQAAAABJRU5ErkJggg==',
    );
    final body = Uint8List.fromList(List.generate(512, (i) => i & 0xff));
    await service.importContent(
      name: 'photo.png',
      size: body.length,
      mime: 'image/png',
      readRange: (offset, length) async =>
          Uint8List.sublistView(body, offset, offset + length),
      thumbnail: png,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [cloudServiceProvider.overrideWithValue(service)],
        child: const MaterialApp(
          locale: Locale('ru'),
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: CloudStorageScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('photo.png'), findsOneWidget);
    expect(
      find.byType(Image),
      findsOneWidget,
      reason: 'the preview replaces the placeholder icon',
    );
    expect(
      find.byIcon(Icons.cloud_done),
      findsNothing,
      reason: 'and it is the preview standing there, not the icon beside it',
    );
  });
  // A note is written once and read many times, so the marks that make it
  // readable have to render somewhere. These pin the toggle and the counter —
  // the two things the editor change touches.
  testWidgets('a note reads as rendered text and writes as raw marks', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final service = CloudService(
      storage,
      _Sync(),
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(1000),
      newId: () => 'note_md',
      integrityChecks: false,
    );
    addTearDown(() {
      unawaited(service.close());
      unawaited(storage.close());
    });
    final note = await service.saveTextNote(
      title: 'shopping',
      body: 'buy **milk** today',
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: CloudNoteEditorScreen(service: service, item: note),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Writing: the body is editable and shows the marks as typed.
    expect(find.widgetWithText(TextField, 'buy **milk** today'), findsOneWidget);
    expect(find.byType(FormattedText), findsNothing);

    await tester.tap(find.byKey(const ValueKey('cloud-note-preview')));
    await tester.pumpAndSettle();

    // Reading: rendered, and the raw body is no longer offered for editing.
    expect(find.byType(FormattedText), findsOneWidget);
    expect(find.widgetWithText(TextField, 'buy **milk** today'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('cloud-note-preview')));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'buy **milk** today'), findsOneWidget);
  });

  testWidgets('a short title is not followed around by a counter', (
    tester,
  ) async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'pw', createIfMissing: true);
    final service = CloudService(
      storage,
      _Sync(),
      contentReceived: const Stream.empty(),
      now: () => DateTime.fromMillisecondsSinceEpoch(1000),
      newId: () => 'note_counter',
      integrityChecks: false,
    );
    addTearDown(() {
      unawaited(service.close());
      unawaited(storage.close());
    });
    final note = await service.saveTextNote(title: 'shopping', body: 'x');

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: CloudNoteEditorScreen(service: service, item: note),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('/512'), findsNothing);

    // It comes back when it is actually information: near the limit.
    await tester.enterText(
      find.widgetWithText(TextField, 'shopping'),
      'x' * 500,
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('/512'), findsOneWidget);
  });
}

class _ConflictingInviteService implements CloudDocumentReplicationService {
  _ConflictingInviteService(this.invite)
    : conflict = CloudDocumentAdoptionConflict(
        invite.frame.root.documentId.hex,
        'local',
        'offer',
      );
  final CloudDocumentPendingInvite invite;
  final CloudDocumentAdoptionConflict conflict;
  final notices = StreamController<void>.broadcast();
  final approved = <CloudDocumentAdoptionConflict>[];
  bool settled = false;
  @override
  bool get canMutate => false;
  @override
  Stream<void> get changes => notices.stream;
  @override
  Future<List<CloudDocumentPendingInvite>> pendingInvites() async =>
      settled ? [] : [invite];
  @override
  Future<List<CloudDocumentView>> listDocuments() async => [];
  @override
  Future<bool> adopt(
    String documentId, {
    CloudDocumentAdoptionConflict? replaceHistory,
  }) async {
    if (replaceHistory == null) throw conflict;
    approved.add(replaceHistory);
    settled = true;
    notices.add(null);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
