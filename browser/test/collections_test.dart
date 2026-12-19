import 'package:xveil_browser/editor_dialogs.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil_browser/collections.dart';

void main() {
  final sent = <CollectionRowData>[];
  bool active = true;
  final dialogs = EditorDialogs();
  Future<void> open(
    WidgetTester tester, {
    bool edit = true,
    bool calendar = false,
  }) async {
    active = true;
    sent.clear();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              SharedCollection(
                dialogs: dialogs,
                document: {
                  'id': 'document',
                  'editor': edit,
                  'grant': 1,
                  'kind': calendar ? 'calendar' : 'taskList',
                  'editable': edit,
                  'rows': <CollectionRowData>[
                    if (!calendar)
                      {
                        'id': '1',
                        'title': 'Задача 1',
                        'notes': 'Описание',
                        'completed': false,
                        'position': 4,
                      },
                  ],
                },
                current: () => active,
                send: sent.add,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.text(calendar ? 'Календарь' : 'Задачи'));
    await tester.pumpAndSettle();
  }

  testWidgets('a task change sends only its changed field', (tester) async {
    await open(tester);
    await tester.tap(find.byType(Checkbox));
    expect(jsonDecode(sent.single['body']), {
      'id': '1',
      'fields': {'completed': true},
    });
    await tester.tap(find.byTooltip('Изменить'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Удалить'));
    await tester.pumpAndSettle();
    expect(sent, hasLength(1));
    await tester.tap(find.text('Удалить'));
    await tester.pumpAndSettle();
    expect(jsonDecode(sent.last['body']), {'id': '1', 'delete': true});
  });
  testWidgets('a viewer has no task actions', (tester) async {
    await open(tester, edit: false);
    expect(find.byTooltip('Изменить'), findsNothing);
    expect(find.text('Добавить задачу'), findsNothing);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).onChanged, isNull);
  });
  testWidgets('calendar event has a valid interval and title', (tester) async {
    await open(tester, calendar: true);
    await tester.tap(find.text('Добавить событие'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, 'Обед');
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    final data = jsonDecode(sent.single['body'])['fields'];
    expect(data['title'], 'Обед');
    expect(data['end'], greaterThan(data['start']));
  });
  testWidgets('a stale draft cannot change a different revision', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('Добавить задачу'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, 'Отчёт');
    active = false;
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(find.textContaining('доступ закрыт'), findsOneWidget);
    expect(sent, isEmpty);
  });
  testWidgets('withdrawal removes only the editor and its open date picker', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.byTooltip('Изменить'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Добавить срок'));
    await tester.pumpAndSettle();
    expect(find.byType(DatePickerDialog), findsOneWidget);
    dialogs.reconcile([
      {'id': 'document', 'editor': true, 'grant': 1, 'version': 'next'},
    ]);
    await tester.pumpAndSettle();
    expect(find.byType(DatePickerDialog), findsOneWidget);
    dialogs.reconcile([]);
    await tester.pumpAndSettle();
    expect(find.byType(DatePickerDialog), findsNothing);
    expect(find.byType(TextFormField), findsNothing);
    expect(find.text('Задачи'), findsOneWidget);
    expect(sent, isEmpty);
  });
  testWidgets('a replacement grant cannot reuse an open editor', (
    tester,
  ) async {
    await open(tester, calendar: true);
    await tester.tap(find.text('Добавить событие'));
    await tester.pumpAndSettle();
    dialogs.reconcile([
      {'id': 'document', 'editor': true, 'grant': 3},
    ]);
    await tester.pumpAndSettle();
    expect(find.byType(TextFormField), findsNothing);
    expect(sent, isEmpty);
  });
  testWidgets(
    'losing editor rights closes the note but keeps an unrelated route',
    (tester) async {
      await open(tester);
      final context = tester.element(find.byType(SharedCollection));
      final note = dialogs.show<String>(
        context: context,
        document: {'id': 'note', 'grant': 1},
        builder: (_) => const AlertDialog(content: Text('Черновик заметки')),
      );
      await tester.pumpAndSettle();
      final other = showDialog<void>(
        context: tester.element(find.byType(SharedCollection)),
        builder: (_) => const AlertDialog(content: Text('Справка')),
      );
      await tester.pumpAndSettle();
      dialogs.reconcile([
        {'id': 'note', 'grant': 1, 'editor': false},
      ]);
      await tester.pumpAndSettle();
      expect(find.text('Справка'), findsOneWidget);
      expect(find.text('Черновик заметки', skipOffstage: false), findsNothing);
      expect(await note, isNull);
      Navigator.of(tester.element(find.text('Справка'))).pop();
      await tester.pumpAndSettle();
      await other;
    },
  );
}
