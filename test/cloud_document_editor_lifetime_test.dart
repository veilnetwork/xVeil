import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/domain/cloud_collection_crdt.dart';
import 'package:xveil/domain/cloud_document.dart';
import 'package:xveil/domain/cloud_rich_text_crdt.dart';
import 'package:xveil/features/storage/cloud_collection_editor.dart';
import 'package:xveil/features/storage/cloud_shared_document_editor.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/cloud_document_replication_service.dart';

class _Documents implements CloudDocumentReplicationService {
  _Documents(this.onLoad);

  Future<CloudRichTextDocumentState?> Function(String) onLoad;
  Future<CloudCollectionDocumentState?> Function(String)? onLoadCollection;
  final notices = StreamController<void>.broadcast();
  final saved = <({String id, String base, String text})>[];
  final changedCollections = <String>[];

  @override
  Stream<void> get changes => notices.stream;

  @override
  Future<CloudRichTextDocumentState?> loadRichText(String documentId) =>
      onLoad(documentId);

  @override
  Future<CloudCollectionDocumentState?> loadCollection(String documentId) =>
      onLoadCollection!(documentId);

  @override
  String newCollectionEntityId() => '42' * 16;

  @override
  Future<CloudDocumentMutationResult?> appendCollectionEdits(
    String documentId,
    List<CloudCollectionEdit> edits, {
    List<String>? parentOperationIds,
  }) async {
    changedCollections.add(documentId);
    return CloudDocumentMutationResult(documentId: documentId);
  }

  @override
  Future<CloudDocumentMutationResult?> saveRichText(
    String documentId, {
    required CloudRichTextSnapshot base,
    required String text,
    required List<CloudRichTextStyle> styles,
  }) async {
    saved.add((id: documentId, base: base.text, text: text));
    return CloudDocumentMutationResult(documentId: documentId);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

CloudRichTextDocumentState _note(
  String text, {
  bool recovered = false,
  CloudDocumentRole? role = CloudDocumentRole.owner,
}) => CloudRichTextDocumentState(
  recovered: recovered,
  snapshot: CloudRichTextSnapshot(
    atoms: [
      for (var i = 0; i < text.length; i++)
        CloudRichTextAtomView(
          id: '$i',
          value: text[i],
          style: const CloudRichTextStyle(),
        ),
    ],
    spans: const [],
    headOperationIds: const [],
    invalidOperationIds: const [],
    unavailableOperationIds: const [],
    hasDocumentDelete: false,
    hasConcurrentRecovery: false,
  ),
  currentEpoch: 0,
  localRole: role,
);

Widget _editor(_Documents documents, [String id = 'a']) => MaterialApp(
  localizationsDelegates: AppL10n.localizationsDelegates,
  supportedLocales: AppL10n.supportedLocales,
  home: Scaffold(
    body: CloudSharedDocumentEditor(service: documents, documentId: id),
  ),
);

Widget _collectionEditor(_Documents documents, String id) => MaterialApp(
  localizationsDelegates: AppL10n.localizationsDelegates,
  supportedLocales: AppL10n.supportedLocales,
  home: Scaffold(
    body: CloudCollectionEditor(service: documents, documentId: id),
  ),
);

CloudCollectionDocumentState _collection(CloudDocumentKind kind) =>
    CloudCollectionDocumentState(
      kind: kind,
      snapshot: const CloudCollectionSnapshot(
        rows: [],
        headOperationIds: [],
        invalidOperationIds: [],
        unavailableOperationIds: [],
      ),
      currentEpoch: 0,
      localRole: CloudDocumentRole.owner,
    );

final _field = find.byKey(const ValueKey('cloud-rich-editor'));
final _save = find.byKey(const ValueKey('cloud-rich-save'));
final _retry = find.byKey(const ValueKey('cloud-rich-retry'));
String _text(WidgetTester tester) =>
    tester.widget<TextField>(_field).controller!.text;

void main() {
  testWidgets('recovered saved snapshot stays read-only until retry succeeds', (tester) async {
    final documents = _Documents((_) async => _note('Readable copy', recovered: true));
    addTearDown(documents.notices.close);
    await tester.pumpWidget(_editor(documents));
    await tester.pumpAndSettle();
    final l = AppL10n.of(tester.element(find.byType(CloudSharedDocumentEditor)));
    expect(_text(tester), 'Readable copy');
    expect(tester.widget<TextField>(_field).readOnly, isTrue);
    expect(find.text(l.cloudSharedRecoveredSnapshot), findsOneWidget);
    expect(documents.saved, isEmpty);
    documents.onLoad = (_) async => _note('Current copy');
    await tester.tap(_retry);
    await tester.pumpAndSettle();
    expect(_text(tester), 'Current copy');
    expect(tester.widget<TextField>(_field).readOnly, isFalse);
    expect(find.text(l.cloudSharedRecoveredSnapshot), findsNothing);
  });

  testWidgets('a shared draft survives Back and access management', (
    tester,
  ) async {
    final documents = _Documents((_) async => _note('Initial'));
    addTearDown(() => unawaited(documents.notices.close()));
    final navKey = GlobalKey<NavigatorState>();
    var managing = false;
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navKey,
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        home: const Scaffold(body: Text('Documents')),
      ),
    );
    unawaited(
      navKey.currentState!.push<void>(
        MaterialPageRoute(
          builder: (context) => Scaffold(
            body: CloudSharedDocumentEditor(
              service: documents,
              documentId: 'a',
              onClose: () => Navigator.pop(context),
              onManage: () {
                managing = true;
                Navigator.pop(context);
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(_field, 'Unsaved draft');
    await tester.pump();

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    expect(dialog, findsOneWidget);
    await tester.tap(
      find.descendant(of: dialog, matching: find.text('Cancel')),
    );
    await tester.pumpAndSettle();
    expect(_text(tester), 'Unsaved draft');

    await tester.tap(find.byKey(const ValueKey('cloud-rich-close')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: dialog, matching: find.text('Cancel')),
    );
    await tester.pumpAndSettle();
    expect(_text(tester), 'Unsaved draft');

    await tester.tap(find.byKey(const ValueKey('cloud-rich-manage')));
    await tester.pumpAndSettle();
    expect(managing, isFalse);
    await tester.tap(
      find.descendant(of: dialog, matching: find.text('Discard changes')),
    );
    await tester.pumpAndSettle();
    expect(managing, isTrue);
    expect(find.text('Documents'), findsOneWidget);
    expect(documents.saved, isEmpty);
  });

  testWidgets('a late task list response cannot replace the current calendar', (
    tester,
  ) async {
    final oldRead = Completer<CloudCollectionDocumentState>();
    final documents = _Documents((_) async => null)
      ..onLoadCollection = (id) => id == 'a'
          ? oldRead.future
          : Future.value(_collection(CloudDocumentKind.calendar));
    addTearDown(() => unawaited(documents.notices.close()));
    await tester.pumpWidget(_collectionEditor(documents, 'a'));
    await tester.pump();
    await tester.pumpWidget(_collectionEditor(documents, 'b'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cloud-event-add')), findsOneWidget);

    oldRead.complete(_collection(CloudDocumentKind.taskList));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cloud-event-add')), findsOneWidget);
    expect(find.byKey(const ValueKey('cloud-task-add')), findsNothing);
  });

  testWidgets(
    'confirming a stale task dialog cannot write to another collection',
    (tester) async {
      final documents = _Documents((_) async => null)
        ..onLoadCollection = (_) async =>
            _collection(CloudDocumentKind.taskList);
      addTearDown(() => unawaited(documents.notices.close()));
      final add = find.byKey(const ValueKey('cloud-task-add'));
      final title = find.byKey(const ValueKey('cloud-task-title'));
      final confirm = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(FilledButton),
      );

      await tester.pumpWidget(_collectionEditor(documents, 'a'));
      await tester.pumpAndSettle();
      await tester.tap(add);
      await tester.pumpAndSettle();
      await tester.enterText(title, 'Task for collection A');
      await tester.pumpWidget(_collectionEditor(documents, 'b'));
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(documents.changedCollections, isEmpty);

      await tester.tap(add);
      await tester.pumpAndSettle();
      await tester.enterText(title, 'Task for collection B');
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(documents.changedCollections, ['b']);
    },
  );

  testWidgets('a lost grant stops editing without erasing an unsaved draft', (
    tester,
  ) async {
    final documents = _Documents((_) async => _note('Initial'));
    addTearDown(() => unawaited(documents.notices.close()));
    await tester.pumpWidget(_editor(documents));
    await tester.pumpAndSettle();
    await tester.enterText(_field, 'Unsaved draft');
    documents.onLoad = (_) async => _note('Historical', role: null);
    documents.notices.add(null);
    await tester.pumpAndSettle();
    expect(_text(tester), 'Unsaved draft');
    expect(tester.widget<TextField>(_field).readOnly, isTrue);
    expect(
      find.textContaining('Your unsaved draft is kept here'),
      findsOneWidget,
    );
    expect(tester.widget<IconButton>(_save).onPressed, isNull);
    expect(documents.saved, isEmpty);
  });

  testWidgets(
    'a remote reload cannot replace a draft created while it was pending',
    (tester) async {
      final documents = _Documents((_) async => _note('Initial'));
      addTearDown(() => unawaited(documents.notices.close()));
      await tester.pumpWidget(_editor(documents));
      await tester.pumpAndSettle();
      final remote = Completer<CloudRichTextDocumentState>();
      documents.onLoad = (_) => remote.future;
      documents.notices.add(null);
      await tester.pump();
      await tester.enterText(_field, 'My draft');
      remote.complete(_note('Remote edit'));
      await tester.pumpAndSettle();
      expect(_text(tester), 'My draft');

      documents.onLoad = (_) async => _note('My draft plus remote');
      await tester.tap(_save);
      await tester.pumpAndSettle();
      expect(documents.saved, [(id: 'a', base: 'Initial', text: 'My draft')]);
      expect(_text(tester), 'My draft plus remote');
    },
  );

  testWidgets(
    'a late read of the previous note cannot bind to a different note',
    (tester) async {
      final oldRead = Completer<CloudRichTextDocumentState>();
      final documents = _Documents(
        (id) => id == 'a' ? oldRead.future : Future.value(_note('Other note')),
      );
      addTearDown(() => unawaited(documents.notices.close()));
      await tester.pumpWidget(_editor(documents));
      await tester.pump();
      await tester.pumpWidget(_editor(documents, 'b'));
      await tester.pump();
      oldRead.complete(_note('Previous note'));
      await tester.pumpAndSettle();
      expect(_text(tester), 'Other note');
    },
  );

  testWidgets(
    'a save waits for its new base and a failed reload allows retry',
    (tester) async {
      final documents = _Documents((_) async => _note('Initial'));
      addTearDown(() => unawaited(documents.notices.close()));
      await tester.pumpWidget(_editor(documents));
      await tester.pumpAndSettle();
      await tester.enterText(_field, 'Saved draft');
      await tester.pump();

      final refresh = Completer<CloudRichTextDocumentState>();
      documents.onLoad = (_) => refresh.future;
      await tester.tap(_save);
      await tester.pump();
      final readOnlyWhileSaving = tester.widget<TextField>(_field).readOnly;
      refresh.completeError(
        StateError('fixture storage temporarily unavailable'),
      );
      await tester.pumpAndSettle();
      expect(readOnlyWhileSaving, isTrue);
      expect(_text(tester), 'Saved draft');
      expect(tester.widget<TextField>(_field).readOnly, isTrue);
      expect(documents.saved, hasLength(1));

      documents.onLoad = (_) async => _note('Saved draft');
      await tester.tap(_retry);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(_field).readOnly, isFalse);
      expect(_text(tester), 'Saved draft');
    },
  );
}
