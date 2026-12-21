import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:file_picker/src/platform/file_picker_platform_interface.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/core/document_export.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/loopback_transport.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/p2p_policy.dart';
import 'package:xveil/features/chat/browser_call_host.dart';
import 'package:xveil/domain/inline_custom_emoji.dart';
import 'package:xveil/domain/message_deletion.dart';
import 'package:xveil/domain/content_manifest.dart';
import 'package:xveil/domain/file_download_policy.dart';
import 'package:xveil/features/chat/cancelable_download_progress.dart';
import 'package:xveil/features/chat/chat_screen.dart';
import 'package:xveil/features/chat/custom_emoji_controller.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/call_slot.dart';
import 'package:xveil/state/media_ffi.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/providers.dart';

final _hex = NodeId(Uint8List.fromList(List.filled(32, 2))).hex;

Widget _host(
  Contact? contact, {
  Locale? locale,
  List<Message> messages = const [],
  Stream<List<Message>>? messagesStream,
  bool useStoredMessages = false,
  HiddenVolumeStorage? storage,
  MessagingService? messaging,
  Stream<Map<String, ContentResumeState>>? resumeState,
  Stream<({String contentId, int done, int total})>? progress,
  bool pushedChat = false,
  CallSlot? callSlot,
}) => ProviderScope(
  overrides: [
    contactProvider(_hex).overrideWith((ref) => Stream.value(contact)),
    if (!useStoredMessages)
      messagesProvider(
        _hex,
      ).overrideWith((ref) => messagesStream ?? Stream.value(messages)),
    if (storage != null) singleSpaceStorageProvider.overrideWithValue(storage),
    if (messaging != null)
      messagingServiceProvider.overrideWithValue(messaging),
    if (callSlot != null) callSlotProvider.overrideWithValue(callSlot),
    if (resumeState != null)
      contentResumeStateProvider.overrideWith(
        (ref) => ContentResumeNotifier.forStream(resumeState),
      ),
    if (progress != null)
      contentProgressProvider.overrideWith(
        (ref) =>
            ContentProgressNotifier.forStreams(progress, const Stream.empty()),
      ),
  ],
  child: MaterialApp(
    locale: locale,
    localizationsDelegates: AppL10n.localizationsDelegates,
    supportedLocales: AppL10n.supportedLocales,
    home: pushedChat ? null : ChatScreen(peerHex: _hex),
    initialRoute: pushedChat ? '/chat' : null,
    routes: pushedChat
        ? {
            '/': (_) => const Scaffold(body: Text('Conversation list fixture')),
            '/chat': (_) => ChatScreen(peerHex: _hex),
          }
        : const {},
  ),
);

Contact _c(ContactStatus s) => Contact(nodeId: NodeId.fromHex(_hex), status: s);

class _DownloadPicker extends FilePickerPlatform {
  _DownloadPicker(this.path);
  final String path;

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async => path;
}

class _AttachmentPicker extends FilePickerPlatform {
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
    bool cancelUploadOnWindowBlur = true,
  }) async => FilePickerResult([
    PlatformFile(name: 'story.bin', size: 1, bytes: Uint8List(1)),
  ]);
}

class _AttachmentSendRefused extends MessagingService {
  _AttachmentSendRefused(super.transport, super.storage);

  @override
  Future<void> sendFile(
    NodeId dst,
    Uint8List bytes,
    String name, {
    String? sourcePath,
  }) async => throw const FileSystemException('Attachment write refused');
}

class _AttachmentStatusFixture extends MessagingService {
  _AttachmentStatusFixture(super.transport, super.storage);

  @override
  Future<void> markRead(String conversationId) async {}

  @override
  Future<void> pruneConversation(NodeId peer) async {}

  @override
  Future<int> sweepDisappearing(NodeId peer) async => 0;
}

class _ForwardOutcome extends MessagingService {
  _ForwardOutcome(super.transport, super.storage);
  final bodies = <String>[];
  bool retryAllowed = false;

  @override
  Future<bool> sendText(
    NodeId dst,
    String text, {
    String? replyToId,
    String? forwardedFrom,
    List<InlineCustomEmoji> customEmoji = const [],
    void Function()? onStored,
  }) async {
    bodies.add(text);
    if (text == 'retry me' && !retryAllowed) return false;
    onStored?.call();
    // First item is retained, but not yet submitted.
    return text != 'already saved';
  }
}

class _CountingStorage extends HiddenVolumeStorage {
  _CountingStorage(FakeKvLogStore backing)
    : super(({required password, required bool create}) => backing);

  final Map<String, int> fileLoads = {};

  @override
  Future<Uint8List?> loadFile(String fileId, {int? maxBytes}) {
    fileLoads.update(fileId, (count) => count + 1, ifAbsent: () => 1);
    return super.loadFile(fileId, maxBytes: maxBytes);
  }
}

class _MutationStorage extends _CountingStorage {
  _MutationStorage() : super(FakeKvLogStore());
  final deletionAttempts = <String>[];
  bool refuseRemaining = true;
  bool loseDeleteReply = true;
  bool? failEditAfterCommit;

  @override
  Future<void> deleteMessage(
    String conversationId,
    String messageId, {
    MessageDeletionIntent? intent,
  }) async {
    deletionAttempts.add(messageId);
    if (messageId == 'm-refused' && refuseRemaining) {
      throw StateError('fixture delete refused');
    }
    await super.deleteMessage(conversationId, messageId, intent: intent);
    if (messageId == 'm-removed' && loseDeleteReply) {
      throw StateError('fixture delete reply lost');
    }
  }

  @override
  Future<int?> editMessage(
    String conversationId,
    String messageId,
    String newBody, {
    int? seq,
    List<InlineCustomEmoji> customEmoji = const [],
    bool reflected = false,
  }) async {
    if (failEditAfterCommit == false) throw StateError('fixture edit refused');
    final result = await super.editMessage(
      conversationId, messageId, newBody,
      seq: seq, customEmoji: customEmoji, reflected: reflected,
    );
    if (failEditAfterCommit == true) throw StateError('fixture edit reply lost');
    return result;
  }
}

class _ComposerStorage extends _CountingStorage {
  _ComposerStorage() : super(FakeKvLogStore());
  Future<void> Function()? beforeAppend;
  bool loseAppendReply = false;

  @override
  Future<Message> appendMessage(Message message) async {
    await beforeAppend?.call();
    final stored = await super.appendMessage(message);
    if (loseAppendReply) throw StateError('Write reply lost');
    return stored;
  }
}

class _DownloadListenerProbe extends MessagingService {
  _DownloadListenerProbe(super.transport, super.storage);

  int receivingListeners = 0;

  @override
  Stream<({String contentId, String name, String? savedToPath})>
  get contentReceived => Stream.multi((events) {
    receivingListeners++;
    final subscription = super.contentReceived.listen(
      events.add,
      onDone: events.close,
    );
    events.onCancel = () {
      receivingListeners--;
      return subscription.cancel();
    };
  });
}

// Navigation contract only. Durable storage and both concurrent writer orders
// are exercised with real MessagingService instances in contact_greeting_order.
class _CancellationResult extends MessagingService {
  _CancellationResult(LoopbackTransport wire, this.removed)
    : super(wire, _CountingStorage(FakeKvLogStore()));
  final bool removed;
  int cancellations = 0;

  @override
  Future<bool> cancelRequest(NodeId peer) async {
    cancellations++;
    return removed;
  }
}

class _DownloadCancellationRefused extends MessagingService {
  _DownloadCancellationRefused(LoopbackTransport wire)
    : super(wire, _CountingStorage(FakeKvLogStore()));
  final resumed = <String>[];
  int cancellations = 0;

  @override
  void resumePausedContentDownload(String contentId) => resumed.add(contentId);

  @override
  Future<String?> cancelContentDownload(
    String contentId, {
    bool discardPartial = false,
  }) async {
    cancellations++;
    throw const FileSystemException('Queue write refused');
  }
}

void main() {
  // These describe a build that HAS a call media engine. The mic, video-note
  // and call affordances are wired to `callMediaAvailableProvider`, and a test
  // binary carries no libveil_media, so saying so is the difference between
  // asserting the shipped shape and asserting an accident of the test host.
  // The last test asserts the other shape.
  setUp(() => VeilMediaNative.debugForceAvailable = true);
  tearDown(() {
    VeilMediaNative.debugForceAvailable = null;
    VeilMediaNative.forgetProbe();
  });

  for (final releasing in [false, true]) {
    testWidgets('a call attempt explains local audio use (releasing=$releasing)',
        (tester) async {
      final slot = CallSlot();
      final lease = slot.acquire(CallSlotOwner.group);
      expect(lease, isNotNull);
      if (releasing) slot.beginRelease(lease);
      await tester.pumpWidget(_host(_c(ContactStatus.accepted), callSlot: slot));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Call'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Audio call'));
      await tester.pumpAndSettle();

      expect(
        find.textContaining(releasing
            ? 'xVeil is still releasing the microphone and camera'
            : 'Another call is already active'),
        findsOneWidget,
      );
    });
  }

  testWidgets('incoming request shows Accept / Block, no composer', (
    tester,
  ) async {
    await tester.pumpWidget(_host(_c(ContactStatus.pendingIncoming)));
    await tester.pump();
    expect(find.text('Accept'), findsOneWidget);
    expect(find.text('Block'), findsOneWidget);
    expect(find.byIcon(Icons.send), findsNothing);
  });

  testWidgets('pending outgoing shows the waiting banner', (tester) async {
    await tester.pumpWidget(_host(_c(ContactStatus.pendingOutgoing)));
    await tester.pump();
    expect(find.textContaining('Waiting for a response'), findsOneWidget);
    expect(find.byIcon(Icons.send), findsNothing);
  });

  for (final acceptedWhileDialogOpen in [false, true]) {
    testWidgets(
      'cancel dialog only leaves chat after successful retraction accepted=$acceptedWhileDialogOpen',
      (tester) async {
        final wire = LoopbackTransport(
          localNodeId: NodeId(Uint8List(32)..fillRange(0, 32, 1)),
        );
        final messaging = _CancellationResult(wire, !acceptedWhileDialogOpen);
        addTearDown(() async {
          await messaging.dispose();
          await wire.dispose();
        });
        await tester.pumpWidget(
          _host(
            _c(ContactStatus.pendingOutgoing),
            messaging: messaging,
            pushedChat: true,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(find.text('Cancel request?'), findsOneWidget);
        await tester.tap(find.widgetWithText(FilledButton, 'Cancel'));
        await tester.pumpAndSettle();
        expect(
          find.byType(ChatScreen),
          acceptedWhileDialogOpen ? findsOneWidget : findsNothing,
        );
        expect(messaging.cancellations, 1);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'accepted shows the normal composer (mic on empty, send on text)',
    (tester) async {
      await tester.pumpWidget(_host(_c(ContactStatus.accepted)));
      await tester.pump();
      // Empty field → hold-to-record mic (Telegram convention); send appears
      // once there is text to send.
      expect(find.byIcon(Icons.mic), findsOneWidget);
      expect(find.byIcon(Icons.send), findsNothing);
      await tester.enterText(find.byType(TextField), 'hi');
      await tester.pump();
      expect(find.byIcon(Icons.send), findsOneWidget);
      expect(find.byIcon(Icons.mic), findsNothing);
      // With an engine an accepted contact can be dialled.
      expect(find.byIcon(Icons.call), findsOneWidget);
    },
  );

  for (final saved in [false, true]) {
    testWidgets(
      'a refused local post preserves the draft and its reply saved=$saved',
      (tester) async {
        final peer = _c(ContactStatus.accepted);
        final storage = _ComposerStorage();
        final transport = LoopbackTransport(
          localNodeId: saved ? peer.nodeId : null,
        );
        final messaging = MessagingService(transport, storage);
        await storage.open(password: 'test', createIfMissing: true);
        await storage.upsertContact(peer);
        final quote = Message(
          id: 'quoted-post',
          conversationId: peer.nodeId.hex,
          direction: MessageDirection.incoming,
          body: 'Message to quote',
          timestamp: DateTime(2026, 1, 1),
        );
        final held = Completer<void>();
        var refuse = false;
        var writes = 0;
        storage.beforeAppend = () async {
          writes++;
          await held.future;
          if (refuse) throw const FileSystemException('Write refused');
        };
        try {
          await tester.pumpWidget(
            _host(
              peer,
              storage: storage,
              messaging: messaging,
              messages: [quote],
            ),
          );
          await tester.pumpAndSettle();
          await tester.longPress(find.text(quote.body));
          await tester.pumpAndSettle();
          await tester.tap(find.byIcon(Icons.reply_outlined));
          await tester.pumpAndSettle();
          final field = find.byType(TextField);
          await tester.enterText(field, 'keep this ');
          final composer =
              tester.widget<TextField>(field).controller!
                  as CustomEmojiEditingController;
          final png = base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
          );
          expect(composer.insertCustomEmoji(png), isTrue);
          await tester.pump();
          final draft = composer.toWireValue();
          await tester.tap(find.byIcon(Icons.send));
          await tester.pump();
          expect(composer.toWireValue().body, draft.body);
          expect(composer.customEmojiCount, 1);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          expect(writes, 1, reason: 'one submission while the store is busy');

          refuse = true;
          held.complete();
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(composer.toWireValue().body, draft.body);
          expect(composer.customEmojiCount, 1);
          expect(
            find.text('Could not save your message. Try again.'),
            findsOneWidget,
          );
          expect(await storage.loadMessages(peer.nodeId.hex), isEmpty);

          storage.beforeAppend = null;
          await tester.tap(find.byIcon(Icons.send));
          await tester.pumpAndSettle();
          final posted = (await storage.loadMessages(peer.nodeId.hex)).single;
          expect(posted.body, draft.body);
          expect(posted.replyToId, quote.id);
          expect(posted.customEmoji.single.dataB64, base64Encode(png));
          expect(composer.text, isEmpty);
        } finally {
          if (!held.isCompleted) held.complete();
          await tester.pumpWidget(const SizedBox.shrink());
          await messaging.dispose();
          await transport.dispose();
          await storage.close();
        }
      },
    );
  }

  for (final lostAppendReply in [false, true]) {
    testWidgets(
      'a committed draft is consumed once lostReply=$lostAppendReply',
      (tester) async {
        final peer = _c(ContactStatus.accepted);
        final storage = _ComposerStorage()..loseAppendReply = lostAppendReply;
        final transport = LoopbackTransport();
        final messaging = MessagingService(transport, storage);
        await storage.open(password: 'test', createIfMissing: true);
        await storage.upsertContact(peer);
        final journal = Completer<void>();
        if (!lostAppendReply) {
          messaging.onMessageStored = (_, _) async {
            await journal.future;
            throw const FileSystemException('Journal write refused');
          };
        }
        try {
          await tester.pumpWidget(
            _host(peer, storage: storage, messaging: messaging),
          );
          await tester.pumpAndSettle();
          final field = find.byType(TextField);
          await tester.enterText(field, 'locally committed');
          await tester.pump();
          await tester.tap(find.byIcon(Icons.send));
          await tester.pumpAndSettle();
          final editor = tester.widget<TextField>(field);
          expect(editor.controller?.text, isEmpty);
          expect(editor.readOnly, isFalse);
          expect(
            (await storage.loadMessages(peer.nodeId.hex)).single.body,
            'locally committed',
          );
          await tester.enterText(field, 'next draft');
          journal.complete();
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(editor.controller?.text, 'next draft');
          expect(
            find.text('Could not save your message. Try again.'),
            findsNothing,
          );
          expect(await storage.loadMessages(peer.nodeId.hex), hasLength(1));
        } finally {
          if (!journal.isCompleted) journal.complete();
          await tester.pumpWidget(const SizedBox.shrink());
          await messaging.dispose();
          await transport.dispose();
          await storage.close();
        }
      },
    );
  }

  for (final (language, call, audio, video) in [
    ('en', 'Call', 'Audio call', 'Video call'),
    ('es', 'Llamar', 'Llamada de voz', 'Videollamada'),
    ('ru', 'Позвонить', 'Аудиозвонок', 'Видеозвонок'),
  ]) {
    testWidgets('one audio and video choice per accepted chat ($language)', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(_c(ContactStatus.accepted), locale: Locale(language)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(call));
      await tester.pumpAndSettle();
      expect(find.text(audio), findsOneWidget);
      expect(find.text(video), findsOneWidget);
      final platform = RegExp(
        'browser|браузер|navegador|xveil web',
        caseSensitive: false,
      );
      expect(find.textContaining(platform), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }

  testWidgets('without native media the unified call respects P2P denial', (
    tester,
  ) async {
    if (!BrowserCallHost.supported) return;
    VeilMediaNative.debugForceAvailable = false;
    final peer = Contact(
      nodeId: NodeId.fromHex(_hex),
      status: ContactStatus.accepted,
      p2pOverride: ContactP2POverride.deny,
    );
    final storage = _ComposerStorage();
    final transport = LoopbackTransport();
    final messaging = MessagingService(transport, storage);
    final slot = CallSlot();
    await storage.open(password: 'test', createIfMissing: true);
    await storage.upsertContact(peer);
    try {
      await tester.pumpWidget(_host(
        peer, storage: storage, messaging: messaging, callSlot: slot,
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Call'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Audio call'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Allow P2P'), findsOneWidget);
      expect(slot.owner, isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await messaging.dispose();
      await transport.dispose();
      await storage.close();
    }
  });

  // The build the desktop plugin CMake now allows on purpose: assembled with
  // no libveil_media. Recording and dialling are not offered, rather than
  // offered and broken. Typing still works, so the chat is not crippled —
  // only the parts that need the engine are gone.
  testWidgets(
    'without native media only supported hosts offer calls',
    (tester) async {
      VeilMediaNative.debugForceAvailable = false;
      await tester.pumpWidget(_host(_c(ContactStatus.accepted)));
      await tester.pump();
      expect(find.byIcon(Icons.mic), findsNothing);
      expect(find.byIcon(Icons.call),
          BrowserCallHost.supported ? findsOneWidget : findsNothing);
      expect(find.byKey(const ValueKey('composer-video-note')), findsNothing);
      // The composer is otherwise intact.
      await tester.enterText(find.byType(TextField), 'hi');
      await tester.pump();
      expect(find.byIcon(Icons.send), findsOneWidget);
    },
  );

  testWidgets('no contact yet shows a connection-request composer', (
    tester,
  ) async {
    await tester.pumpWidget(_host(null));
    await tester.pump();
    expect(find.byIcon(Icons.send), findsOneWidget);
    expect(find.text('Write a connection request…'), findsOneWidget);
  });

  testWidgets('accepted contact can attach a file', (tester) async {
    await tester.pumpWidget(_host(_c(ContactStatus.accepted)));
    await tester.pump();
    expect(find.byIcon(Icons.attach_file), findsOneWidget);
  });

  testWidgets('an unusable attachment reports source loss and offers retry', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final cid = 'ab' * 32;
    final (storage, transport, messaging) = (await tester.runAsync(() async {
      final storage = _CountingStorage(FakeKvLogStore());
      await storage.open(password: 'fixture', createIfMissing: true);
      await storage.storeFile(cid, Uint8List.fromList([1, 2, 3]));
      await storage.putSetting(
        'gone:$cid',
        'stored-copy-unusable:2026-12-02T00:00:00Z',
      );
      final transport = LoopbackTransport();
      return (storage, transport, _AttachmentStatusFixture(transport, storage));
    }))!;
    final contact = _c(ContactStatus.accepted);
    try {
      await tester.pumpWidget(
        _host(
          contact,
          storage: storage,
          messaging: messaging,
          resumeState: const Stream.empty(),
          messages: [
            Message(
              id: 'damaged',
              conversationId: _hex,
              direction: MessageDirection.incoming,
              body: 'document.bin',
              timestamp: DateTime.utc(2026, 12, 2),
              fileId: cid,
              fileContentId: cid,
              fileName: 'document.bin',
              fileSize: 3,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      final gone = find.text(
        'The sender no longer has this file — ask them to send it again.',
      );
      expect(gone, findsOneWidget);

      await tester.tap(gone);
      await tester.pumpAndSettle();
      expect(find.text('Save unencrypted'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        await messaging.dispose();
        await transport.dispose();
        await storage.close();
      });
    }
  });

  testWidgets('save from the chat aborts a corrupt attachment export', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    final exported = BytesBuilder();
    messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
      calls.add(call.method);
      if (call.method == 'write') {
        exported.add((call.arguments as Map)['bytes'] as Uint8List);
      }
      return call.method == 'open' ? {'id': 'opaque'} : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(documentExportChannel, null);
    });
    final bytes = Uint8List(2501)..fillRange(0, 2501, 42);
    final manifest = ContentManifest.fromBytes(
      'document.bin',
      bytes,
      pieceSize: 1024,
    );
    final cid = manifest.contentId;
    final (storage, transport, messaging) = (await tester.runAsync(() async {
      final storage = _CountingStorage(FakeKvLogStore());
      await storage.open(password: 'fixture', createIfMissing: true);
      await storage.storeFile(cid, Uint8List.fromList(bytes)..[1024] = 43);
      await storage.storeFile(
        'mf:$cid',
        utf8.encode(jsonEncode(manifest.toJson())),
      );
      final transport = LoopbackTransport();
      return (storage, transport, _AttachmentStatusFixture(transport, storage));
    }))!;
    final previousPlatform = debugDefaultTargetPlatformOverride;
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await tester.pumpWidget(
        _host(
          _c(ContactStatus.accepted),
          storage: storage,
          messaging: messaging,
          resumeState: const Stream.empty(),
          messages: [
            Message(
              id: 'damaged',
              conversationId: _hex,
              direction: MessageDirection.incoming,
              body: manifest.name,
              timestamp: DateTime.utc(2026, 12, 2),
              fileId: cid,
              fileContentId: cid,
              fileName: manifest.name,
              fileSize: bytes.length,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(manifest.name));
      await tester.pumpAndSettle();
      expect(calls, ['open', 'write', 'abort']);
      expect(exported.takeBytes(), Uint8List.sublistView(bytes, 0, 1024));
      expect(
        find.text("Couldn't verify this attachment. Get a fresh copy."),
        findsOneWidget,
      );
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = previousPlatform;
      await tester.runAsync(() async {
        await messaging.dispose();
        await transport.dispose();
        await storage.close();
      });
    }
  });

  testWidgets('leaving the chat aborts a pending document finish', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final finish = Completer<void>();
    final calls = <String>[];
    messenger.setMockMethodCallHandler(documentExportChannel, (call) async {
      calls.add(call.method);
      if (call.method == 'finish') await finish.future;
      return call.method == 'open' ? {'id': 'opaque'} : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(documentExportChannel, null);
    });
    final bytes = Uint8List.fromList([1, 2, 3]);
    final manifest = ContentManifest.fromBytes('document.bin', bytes);
    final cid = manifest.contentId;
    final (storage, transport, messaging) = (await tester.runAsync(() async {
      final storage = _CountingStorage(FakeKvLogStore());
      await storage.open(password: 'fixture', createIfMissing: true);
      await storage.storeFile(cid, bytes);
      await storage.storeFile(
        'mf:$cid',
        utf8.encode(jsonEncode(manifest.toJson())),
      );
      final transport = LoopbackTransport();
      return (storage, transport, _AttachmentStatusFixture(transport, storage));
    }))!;
    final previousPlatform = debugDefaultTargetPlatformOverride;
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await tester.pumpWidget(
        _host(
          _c(ContactStatus.accepted),
          storage: storage,
          messaging: messaging,
          resumeState: const Stream.empty(),
          messages: [
            Message(
              id: 'fixture',
              conversationId: _hex,
              direction: MessageDirection.incoming,
              body: manifest.name,
              timestamp: DateTime.utc(2026, 12, 2),
              fileId: cid,
              fileContentId: cid,
              fileName: manifest.name,
              fileSize: bytes.length,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(manifest.name));
      for (var i = 0; i < 40 && !calls.contains('finish'); i++) {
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
      debugDefaultTargetPlatformOverride = previousPlatform;
      await tester.runAsync(() async {
        await messaging.dispose();
        await transport.dispose();
        await storage.close();
      });
    }
  });

  testWidgets('a refused attachment send shows an error in the chat', (
    tester,
  ) async {
    final previous = FilePickerPlatform.instance;
    FilePickerPlatform.instance = _AttachmentPicker();
    addTearDown(() => FilePickerPlatform.instance = previous);
    final storage = _CountingStorage(FakeKvLogStore());
    final wire = LoopbackTransport();
    final messaging = _AttachmentSendRefused(wire, storage);
    addTearDown(() async {
      await messaging.dispose();
      await wire.dispose();
    });
    await tester.pumpWidget(
      _host(_c(ContactStatus.accepted), storage: storage, messaging: messaging),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.attach_file));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Upload file'));
    await tester.pumpAndSettle();
    expect(
      find.text('Could not send the attachment. Try again.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  Message txt(
    String body, {
    required MessageDirection dir,
    bool edited = false,
  }) => Message(
    id: 'm-$body',
    conversationId: _hex,
    direction: dir,
    body: body,
    timestamp: DateTime(2026, 1, 1),
    edited: edited,
  );

  testWidgets('batch deletion reports incomplete effects and retains only unremoved rows', (tester) async {
    final storage = _MutationStorage();
    final transport = LoopbackTransport();
    final messaging = MessagingService(transport, storage);
    final peer = _c(ContactStatus.accepted);
    await storage.open(password: 'fixture', createIfMissing: true);
    await storage.upsertContact(peer);
    for (final body in ['removed', 'refused', 'success']) {
      await storage.appendMessage(txt(body, dir: MessageDirection.incoming));
    }
    try {
      await tester.pumpWidget(_host(
        peer, storage: storage, messaging: messaging, useStoredMessages: true,
      ));
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(ChatScreen)));
      await tester.longPress(find.text('removed'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.chatMsgSelect));
      await tester.pumpAndSettle();
      await tester.tap(find.text('refused'));
      await tester.tap(find.text('success'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, '3'), findsOneWidget);
      await tester.tap(find.byTooltip(l.chatMsgDelete));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.chatMsgDeleteForMe));
      await tester.pumpAndSettle();

      expect(find.text(l.chatDeleteIncomplete(2)), findsOneWidget);
      expect(find.widgetWithText(AppBar, '1'), findsOneWidget);
      expect((await storage.loadMessages(_hex)).map((m) => m.body), ['refused']);
      expect(storage.deletionAttempts.toSet(), {'m-removed', 'm-refused', 'm-success'});
      expect(storage.deletionAttempts.length, 3);
      expect(tester.takeException(), isNull);

      storage.refuseRemaining = false;
      await tester.tap(find.byTooltip(l.chatMsgDelete));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.chatMsgDeleteForMe));
      await tester.pumpAndSettle();
      expect(await storage.loadMessages(_hex), isEmpty);
      expect(storage.deletionAttempts.last, 'm-refused');
      expect(storage.deletionAttempts.length, 4);
      expect(find.widgetWithText(AppBar, '1'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await messaging.dispose();
      await transport.dispose();
      await storage.close();
    }
  });

  testWidgets('a removed selected message does not leave a stale selection bar', (tester) async {
    final storage = _CountingStorage(FakeKvLogStore());
    final transport = LoopbackTransport();
    final messaging = MessagingService(transport, storage);
    final peer = _c(ContactStatus.accepted);
    await storage.open(password: 'fixture', createIfMissing: true);
    await storage.upsertContact(peer);
    await storage.appendMessage(txt('selected row', dir: MessageDirection.incoming));
    try {
      await tester.pumpWidget(_host(
        peer, storage: storage, messaging: messaging, useStoredMessages: true,
      ));
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(ChatScreen)));
      await tester.longPress(find.text('selected row'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.chatMsgSelect));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, '1'), findsOneWidget);

      // The row disappeared while the selection was open.
      await messaging.deleteMessageLocally('m-selected row', conversationId: _hex);
      expect(await storage.loadMessageById(_hex, 'm-selected row'), isNull);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, '1'), findsNothing);
      expect(find.text('selected row'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await messaging.dispose();
      await transport.dispose();
      await storage.close();
    }
  });

  for (final afterCommit in [false, true, null]) {
    testWidgets('edit outcome matches committed row, afterCommit=$afterCommit', (tester) async {
      final storage = _MutationStorage()..failEditAfterCommit = afterCommit;
      final transport = LoopbackTransport();
      final messaging = MessagingService(transport, storage);
      final peer = _c(ContactStatus.accepted);
      await storage.open(password: 'fixture', createIfMissing: true);
      await storage.upsertContact(peer);
      await storage.appendMessage(txt('original', dir: MessageDirection.outgoing));
      try {
        await tester.pumpWidget(_host(
          peer, storage: storage, messaging: messaging, useStoredMessages: true,
        ));
        await tester.pumpAndSettle();
        final l = AppL10n.of(tester.element(find.byType(ChatScreen)));
        await tester.longPress(find.text('original'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(l.chatMsgEdit));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)),
          'changed',
        );
        await tester.tap(find.text(l.chatEditSave));
        await tester.pumpAndSettle();
        expect(find.text(l.chatEditUnconfirmed), afterCommit == null ? findsNothing : findsOneWidget);
        final expected = afterCommit == false ? 'original' : 'changed';
        expect((await storage.loadMessageById(_hex, 'm-original'))!.body, expected);
        expect(find.text(expected), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await messaging.dispose();
        await transport.dispose();
        await storage.close();
      }
    });
  }

  testWidgets('partial forwarding keeps only unsaved items selected', (tester) async {
    final storage = _CountingStorage(FakeKvLogStore());
    final transport = LoopbackTransport();
    final messaging = _ForwardOutcome(transport, storage);
    final peer = Contact(
      nodeId: NodeId.fromHex(_hex),
      name: 'Forward fixture',
      status: ContactStatus.accepted,
    );
    await storage.open(password: 'fixture', createIfMissing: true);
    await storage.upsertContact(peer);
    try {
      await tester.pumpWidget(_host(
        peer,
        storage: storage,
        messaging: messaging,
        messages: [
          txt('already saved', dir: MessageDirection.incoming),
          txt('retry me', dir: MessageDirection.incoming),
        ],
      ));
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(ChatScreen)));
      await tester.longPress(find.text('already saved'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.chatMsgSelect));
      await tester.pumpAndSettle();
      await tester.tap(find.text('retry me'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, '2'), findsOneWidget);
      await tester.tap(find.byTooltip(l.chatMsgForward));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Forward fixture').last);
      await tester.pumpAndSettle();
      expect(find.text(l.chatForwardResult(1, 2, 1)), findsOneWidget);
      expect(find.widgetWithText(AppBar, '1'), findsOneWidget);
      expect(messaging.bodies, ['already saved', 'retry me']);

      // Retry only the item that was never saved. The first is already in
      // the destination chat and must not be duplicated.
      messaging.retryAllowed = true;
      await tester.tap(find.byTooltip(l.chatMsgForward));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Forward fixture').last);
      await tester.pumpAndSettle();
      expect(messaging.bodies, ['already saved', 'retry me', 'retry me']);
      expect(find.widgetWithText(AppBar, '1'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await messaging.dispose();
      await transport.dispose();
      await storage.close();
    }
  });

  testWidgets('long-press on own message offers edit + both deletes', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        _c(ContactStatus.accepted),
        messages: [txt('hi', dir: MessageDirection.outgoing)],
      ),
    );
    await tester.pump();
    await tester.longPress(find.text('hi'));
    await tester.pumpAndSettle();
    expect(find.text('Edit'), findsOneWidget);
    expect(find.text('Delete for everyone'), findsOneWidget);
    expect(find.text('Delete for me'), findsOneWidget);
  });

  testWidgets('long-press on a received message offers only "delete for me"', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        _c(ContactStatus.accepted),
        messages: [txt('hello', dir: MessageDirection.incoming)],
      ),
    );
    await tester.pump();
    await tester.longPress(find.text('hello'));
    await tester.pumpAndSettle();
    expect(find.text('Edit'), findsNothing);
    expect(find.text('Delete for everyone'), findsNothing);
    expect(find.text('Delete for me'), findsOneWidget);
  });

  testWidgets('an edited message renders the "edited" marker', (tester) async {
    await tester.pumpWidget(
      _host(
        _c(ContactStatus.accepted),
        messages: [txt('fixed', dir: MessageDirection.outgoing, edited: true)],
      ),
    );
    await tester.pump();
    expect(find.text('edited'), findsOneWidget);
  });

  testWidgets('a file message renders with its name + a save affordance', (
    tester,
  ) async {
    // A NON-image: images render as inline previews (the _ImagePreview
    // branch) since the media epic — the classic file row + save affordance
    // is the document path.
    final fileMsg = Message(
      id: 'f1',
      conversationId: _hex,
      direction: MessageDirection.incoming,
      body: '📎 report.pdf',
      timestamp: DateTime(2026, 1, 1),
      fileId: 'fid',
      fileName: 'report.pdf',
    );
    await tester.pumpWidget(
      _host(_c(ContactStatus.accepted), messages: [fileMsg]),
    );
    await tester.pump();
    expect(find.text('report.pdf'), findsOneWidget);
    // Type-specific document icon (media epic): .pdf renders the PDF glyph.
    expect(find.byIcon(Icons.picture_as_pdf_outlined), findsOneWidget);
    // A held file (fileId set / hasFile) shows the "downloaded ✓" affordance —
    // unmistakable from the plain down-arrow of an un-fetched OFFER
    // (Icons.download_outlined). tap still exports/saves it.
    expect(find.byIcon(Icons.download_done_outlined), findsOneWidget);
    expect(find.byIcon(Icons.download_outlined), findsNothing);
  });

  testWidgets(
    'paused file replaces stale progress and shows progress again after resume',
    (tester) async {
      const cid = 'fixture-content';
      final resume =
          StreamController<Map<String, ContentResumeState>>.broadcast();
      final progress =
          StreamController<
            ({String contentId, int done, int total})
          >.broadcast();
      addTearDown(resume.close);
      addTearDown(progress.close);
      await tester.pumpWidget(
        _host(
          _c(ContactStatus.accepted),
          resumeState: resume.stream,
          progress: progress.stream,
          messages: [
            Message(
              id: 'offer',
              conversationId: _hex,
              direction: MessageDirection.incoming,
              body: 'document.pdf',
              timestamp: DateTime(2026, 1, 1),
              fileContentId: cid,
              fileName: 'document.pdf',
            ),
          ],
        ),
      );
      await tester.pump();
      final indicator = find.byType(CancelableDownloadProgress);
      resume.add({cid: ContentResumeState.retrying});
      progress.add((contentId: cid, done: 1, total: 4));
      await tester.pump();
      expect(
        tester.widget<CancelableDownloadProgress>(indicator).progress,
        0.25,
      );
      resume.add({cid: ContentResumeState.paused});
      await tester.pump();
      expect(find.text('Download paused'), findsOneWidget);
      expect(
        tester.widget<CancelableDownloadProgress>(indicator).paused,
        isTrue,
      );
      expect(
        find.descendant(
          of: indicator,
          matching: find.byType(CircularProgressIndicator),
        ),
        findsNothing,
      );
      resume.add({cid: ContentResumeState.retrying});
      progress.add((contentId: cid, done: 2, total: 4));
      await tester.pump();
      expect(find.text('Download paused'), findsNothing);
      expect(
        tester.widget<CancelableDownloadProgress>(indicator).progress,
        0.5,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('paused attachment resumes separately from cancellation', (
    tester,
  ) async {
    const cid = 'fixture-content';
    final wire = LoopbackTransport();
    final service = _DownloadCancellationRefused(wire);
    final resume =
        StreamController<Map<String, ContentResumeState>>.broadcast();
    addTearDown(wire.dispose);
    addTearDown(service.dispose);
    addTearDown(resume.close);
    await tester.pumpWidget(
      _host(
        _c(ContactStatus.accepted),
        messaging: service,
        resumeState: resume.stream,
        messages: [
          Message(
            id: 'offer',
            conversationId: _hex,
            direction: MessageDirection.incoming,
            body: 'document.pdf',
            timestamp: DateTime(2026, 1, 1),
            fileContentId: cid,
            fileName: 'document.pdf',
          ),
        ],
      ),
    );
    await tester.pump();
    resume.add({cid: ContentResumeState.paused});
    await tester.pump();
    await tester.tap(find.text('document.pdf'));
    await tester.pump();
    expect(service.resumed, [cid]);
    expect(service.cancellations, 0);
    await tester.tap(find.byType(CancelableDownloadProgress));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue downloading'));
    await tester.pumpAndSettle();
    expect(service.resumed, [cid, cid]);
    expect(service.cancellations, 0);
    await tester.tap(find.byType(CancelableDownloadProgress));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    expect(service.cancellations, 1);
    expect(
      find.textContaining('The download may resume after a restart.'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a reoffer timeout keeps the selected plaintext file and shows retrying',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final dir = Directory.systemTemp.createTempSync('xveil-chat-resume-');
      final file = File('${dir.path}/large.bin');
      final picker = FilePickerPlatform.instance;
      FilePickerPlatform.instance = _DownloadPicker(file.path);
      final storage = _CountingStorage(FakeKvLogStore());
      final transport = LoopbackTransport();
      final messaging = _DownloadListenerProbe(transport, storage);
      addTearDown(() {
        FilePickerPlatform.instance = picker;
        dir.deleteSync(recursive: true);
      });
      final contact = _c(ContactStatus.accepted);
      await storage.open(password: 'test', createIfMissing: true);
      await storage.upsertContact(contact);
      await messaging.setFileDownloadPolicy(
        messaging.fileDownloadPolicy.copyWith(
          largeFileMode: LargeFileMode.open,
        ),
      );
      final cid = 'a' * 64;
      await tester.pumpWidget(
        _host(
          contact,
          storage: storage,
          messaging: messaging,
          messages: [
            Message(
              id: 'large-offer',
              conversationId: _hex,
              direction: MessageDirection.incoming,
              body: 'large.bin',
              timestamp: DateTime(2026, 1, 1),
              fileContentId: cid,
              fileName: 'large.bin',
              fileSize: 64 * 1024 * 1024,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      final failures = <String>[];
      final failureSub = messaging.contentDownloadFailed.listen(failures.add);
      var listenersAfterClose = -1;
      try {
        await tester.tap(find.text('large.bin'));
        await tester.pump();
        // Reserving the destination now runs in a file-worker isolate. Drain
        // its real I/O before advancing the fake reoffer clock.
        for (var i = 0; i < 200; i++) {
          if ((await messaging.pendingAutoResumeContentIds()).contains(cid)) {
            break;
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(await messaging.pendingAutoResumeContentIds(), [cid]);
        // The destination may already contain data from an interrupted pull.
        file.writeAsBytesSync([11, 22, 33]);
        await tester.pump(const Duration(seconds: 21));
        for (var i = 0; i < 200 && failures.isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(failures, [cid]);
        expect(await messaging.pendingAutoResumeContentIds(), [cid]);
        expect(file.existsSync(), isTrue);
        expect(file.readAsBytesSync(), [11, 22, 33]);
        expect(
          find.text(
            AppL10n.of(tester.element(find.byType(ChatScreen))).fileResuming,
          ),
          findsOneWidget,
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        listenersAfterClose = messaging.receivingListeners;
        final cleanup = () async {
          await failureSub.cancel();
          await messaging.dispose();
          await transport.dispose();
          await storage.close();
        }();
        // Drain callbacks from the fake clock and the native file close.
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
        await cleanup;
      }
      expect(listenersAfterClose, 0);
    },
    skip: Platform.isAndroid || Platform.isIOS,
  );

  testWidgets('a sticker blob is not re-read on every messages rebuild', (
    tester,
  ) async {
    final storage = _CountingStorage(FakeKvLogStore());
    await storage.open(password: 'test', createIfMissing: true);
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScL7WQAAAABJRU5ErkJggg==',
    );
    await storage.storeFile('sticker-1', png, name: 'one.stkr');
    final sticker = Message(
      id: 's1',
      conversationId: _hex,
      direction: MessageDirection.incoming,
      body: '📎 one.stkr',
      timestamp: DateTime(2026, 1, 1),
      fileId: 'sticker-1',
      fileName: 'one.stkr',
    );
    final updates = StreamController<List<Message>>.broadcast();

    await tester.pumpWidget(
      _host(
        _c(ContactStatus.accepted),
        messagesStream: updates.stream,
        storage: storage,
      ),
    );
    updates.add([sticker]);
    await tester.pump();
    await tester.pump();
    expect(storage.fileLoads['sticker-1'], 1);

    for (var i = 0; i < 5; i++) {
      updates.add([sticker]);
      await tester.pump();
    }
    expect(storage.fileLoads['sticker-1'], 1);
    // Dispose the StreamProvider subscriber before awaiting controller close.
    await tester.pumpWidget(const SizedBox.shrink());
    await updates.close();
    await storage.close();
  });
}
