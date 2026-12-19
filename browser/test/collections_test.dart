import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil_browser/collections.dart';

void main() {
  final sent = <CollectionRowData>[];
  bool active = true;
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
                document: {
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
}
