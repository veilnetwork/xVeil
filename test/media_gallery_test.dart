// Conversation media gallery (media epic: "свайп между медиа"): the pure
// item collector feeding the swipeable viewer — downloaded images only, in
// display order; the paging interaction itself is device-smoked.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/features/chat/chat_screen.dart';
import 'package:xveil/features/common/attachment_image.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/messaging_providers.dart';
import 'package:xveil/state/providers.dart';

final _peer = NodeId.fromHex('11' * 32);
final _photo = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+M9QDwADhgGAWjR9'
  'awAAAABJRU5ErkJggg==',
);

class _PhotoStorage extends HiddenVolumeStorage {
  _PhotoStorage({
    this.inlineRead,
    this.lateRead,
    this.refuse = false,
    this.bytes,
  }) : super(({required password, required create}) => FakeKvLogStore());

  final Future<Uint8List?>? inlineRead;
  final Future<Uint8List?>? lateRead;
  final Uint8List? bytes;
  final bool refuse;
  final reads = <String>[];

  @override
  Future<Uint8List?> loadFile(String fileId, {int? maxBytes}) async {
    if (fileId != 'photo' && fileId != 'photo-updated') {
      return super.loadFile(fileId, maxBytes: maxBytes);
    }
    reads.add(fileId);
    if (fileId == 'photo-updated') return null;
    if (refuse) throw const FileSystemException('Photo could not be read');
    if (reads.length == 1 && inlineRead != null) return inlineRead;
    if (reads.length == 2 && lateRead != null) return lateRead;
    return bytes ?? _photo;
  }
}

Widget _chat(ProviderContainer providers) => UncontrolledProviderScope(
  container: providers,
  child: MaterialApp(
    localizationsDelegates: AppL10n.localizationsDelegates,
    supportedLocales: AppL10n.supportedLocales,
    home: ChatScreen(peerHex: _peer.hex),
  ),
);

Message _attachmentMessage() => Message(
  id: 'm1',
  conversationId: _peer.hex,
  direction: MessageDirection.incoming,
  status: MessageStatus.delivered,
  body: 'Photo',
  timestamp: DateTime.utc(2026, 8, 27),
  fileId: 'photo',
  fileName: 'photo.png',
);

ProviderContainer _providers(
  _PhotoStorage Function() storage, {
  Stream<List<Message>>? messages,
}) => ProviderContainer(
  overrides: [
    storageProvider.overrideWith((_) => storage()),
    contactProvider(_peer.hex).overrideWith(
      (_) =>
          Stream.value(Contact(nodeId: _peer, status: ContactStatus.accepted)),
    ),
    messagesProvider(
      _peer.hex,
    ).overrideWith((_) => messages ?? Stream.value([_attachmentMessage()])),
  ],
);

Message _msg(
  String id, {
  String? fileId,
  String? fileContentId,
  String? name,
}) => Message(
  id: id,
  conversationId: 'c',
  direction: MessageDirection.incoming,
  body: name == null ? 'text' : '📎 $name',
  timestamp: DateTime(2026, 1, 1),
  fileId: fileId,
  fileContentId: fileContentId,
  fileName: name,
);

void main() {
  for (final delayed in [false, true]) {
    testWidgets('a gallery closes with its identity (read pending=$delayed)', (
      tester,
    ) async {
      final pending = delayed ? Completer<Uint8List?>() : null;
      final original = _PhotoStorage(lateRead: pending?.future);
      final replacement = _PhotoStorage(refuse: true);
      await original.open(password: 'fixture', createIfMissing: true);
      await replacement.open(password: 'fixture', createIfMissing: true);
      var active = original;
      final providers = _providers(() => active);
      addTearDown(providers.dispose);
      await tester.pumpWidget(_chat(providers));
      await tester.pumpAndSettle();
      final photo = find.byType(AttachmentImage);
      expect(photo, findsOneWidget);
      final preview = find.ancestor(
        of: photo,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is GestureDetector &&
              widget.child is ClipRRect &&
              widget.onTap != null,
        ),
      );
      tester.widget<GestureDetector>(preview).onTap!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(PageView), findsOneWidget);
      expect(original.reads, ['photo', 'photo']);

      active = replacement;
      providers.invalidate(storageProvider);
      await tester.pump();
      pending?.complete(_photo);
      await tester.pumpAndSettle();
      final galleryClosed = find.byType(PageView).evaluate().isEmpty;
      final titleHidden = find.text('photo.png').evaluate().isEmpty;
      await tester.pumpWidget(const SizedBox.shrink());
      expect(galleryClosed, isTrue);
      expect(titleHidden, isTrue);
      expect(replacement.reads, isEmpty);
    });
  }

  testWidgets('a refused picture read leaves the download action usable', (
    tester,
  ) async {
    final storage = _PhotoStorage(refuse: true);
    await storage.open(password: 'fixture', createIfMissing: true);
    final providers = _providers(() => storage);
    addTearDown(providers.dispose);
    await tester.pumpWidget(_chat(providers));
    await tester.pumpAndSettle();
    final error = tester.takeException();
    final chipVisible = find.text('photo.png').evaluate().isNotEmpty;
    await tester.pumpWidget(const SizedBox.shrink());
    expect(error, isNull);
    expect(chipVisible, isTrue);
  });

  testWidgets('an invalid photo still has a file action in the chat', (
    tester,
  ) async {
    final storage = _PhotoStorage(bytes: Uint8List.fromList([1, 2, 3]));
    await storage.open(password: 'fixture', createIfMissing: true);
    final providers = _providers(() => storage);
    addTearDown(providers.dispose);
    await tester.pumpWidget(_chat(providers));
    await tester.pumpAndSettle();
    final image = find.byType(Image);
    expect(image, findsOneWidget);
    await tester.runAsync(
      () => precacheImage(
        tester.widget<Image>(image).image,
        tester.element(image),
        onError: (_, _) {},
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('photo.png'), findsOneWidget);
    expect(
      find.ancestor(of: find.text('photo.png'), matching: find.byType(InkWell)),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a late photo cannot fill the preview for a different file key', (
    tester,
  ) async {
    final oldRead = Completer<Uint8List?>();
    final updates = StreamController<List<Message>>.broadcast();
    addTearDown(() => unawaited(updates.close()));
    final storage = _PhotoStorage(inlineRead: oldRead.future);
    await storage.open(password: 'fixture', createIfMissing: true);
    final providers = _providers(() => storage, messages: updates.stream);
    addTearDown(providers.dispose);
    await tester.pumpWidget(_chat(providers));
    final first = _attachmentMessage();
    updates.add([first]);
    await tester.pump();
    await tester.pump();
    expect(storage.reads, ['photo']);

    updates.add([first.copyWith(fileId: 'photo-updated')]);
    await tester.pump();
    oldRead.complete(_photo);
    await tester.pumpAndSettle();
    expect(storage.reads, ['photo', 'photo-updated']);
    expect(find.text('photo.png'), findsOneWidget);
    expect(find.byType(AttachmentImage), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('collects image messages in display order, keyed like the bubble', () {
    final items = conversationGalleryItems([
      _msg('t1'), // plain text — out
      _msg('a', fileId: 'fa', name: 'a.png'),
      _msg('doc', fileId: 'fd', name: 'report.pdf'), // non-image — out
      _msg('b', fileId: 'fb', name: 'B.JPEG'), // extension case-insensitive
      // Offered / content-path image: keyed by contentId (an incoming
      // content-path image keeps fileContentId even after download).
      _msg('offered', fileContentId: 'cid', name: 'later.png'),
      _msg('c', fileId: 'fc', name: 'c.webp'),
    ]);
    expect(items.map((i) => i.id), ['a', 'b', 'offered', 'c']);
    expect(items.map((i) => i.fileKey), ['fa', 'fb', 'cid', 'fc']);
    expect(items[1].name, 'B.JPEG');
  });

  _iconTests();

  test('empty and no-media conversations yield an empty set', () {
    expect(conversationGalleryItems(const []), isEmpty);
    expect(
      conversationGalleryItems([
        _msg('t1'),
        _msg('d', fileId: 'x', name: 'x.zip'),
      ]),
      isEmpty,
    );
  });

  test('raw gallery byte cache is bounded to current and adjacent pages', () {
    final items = <GalleryItem>[
      for (var i = 0; i < 100; i++)
        (id: 'm$i', fileKey: 'f$i', name: '$i.png', thumb: null),
    ];

    expect(mediaGalleryRetainedKeys(items, 50), {'f49', 'f50', 'f51'});
    expect(mediaGalleryRetainedKeys(items, 0), {'f0', 'f1'});
    expect(mediaGalleryRetainedKeys(items, 99), {'f98', 'f99'});
    expect(mediaGalleryRetainedKeys(items, 500), {'f98', 'f99'});
    expect(mediaGalleryRetainedKeys(const [], 0), isEmpty);
  });

  test('inline media decode tracks physical pixels and stays bounded', () {
    expect(mediaPreviewCacheDimension(280, 1), 280);
    expect(mediaPreviewCacheDimension(280, 3), 840);
    expect(mediaPreviewCacheDimension(280, 100), 2048);
    expect(mediaPreviewCacheDimension(0, 3), 1);
    expect(mediaPreviewCacheDimension(double.nan, 3), 1);
  });
}

// documentIcon: pure extension→icon mapping for the document file row.
// (Lives here with the other media-epic pure helpers.)

void _iconTests() {
  test('documentIcon maps known types and falls back generically', () {
    expect(documentIcon('a.pdf'), Icons.picture_as_pdf_outlined);
    expect(documentIcon('A.ZIP'), Icons.folder_zip_outlined);
    expect(documentIcon('voice.opus'), Icons.audiotrack_outlined);
    expect(documentIcon('clip.mp4'), Icons.movie_outlined);
    expect(documentIcon('sheet.csv'), Icons.table_chart_outlined);
    expect(documentIcon('notes.md'), Icons.article_outlined);
    expect(documentIcon('mystery.bin'), Icons.insert_drive_file_outlined);
    expect(documentIcon('noext'), Icons.insert_drive_file_outlined);
    expect(documentIcon(null), Icons.insert_drive_file_outlined);
  });
}
