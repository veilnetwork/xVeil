import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil_browser/history.dart';

void main() {
  final rows = List<HistoryRow>.generate(
    205,
    (n) => {
      's': n,
      'mine': n.isOdd,
      'b': n == 0 ? 'Первое сообщение' : 'Текст $n',
    },
  );
  test('only a whole suffix fits the sealed chat checkpoint', () {
    expect(recentHistory(rows), rows.sublist(105));
    final long = [
      for (final row in rows) {...row, 'b': 'я' * 400},
    ];
    final saved = recentHistory(long);
    expect(saved.length, lessThan(100));
    expect(saved.last, same(long.last));
    expect(utf8.encode(jsonEncode(saved)).length, lessThanOrEqualTo(60000));
    expect(
      utf8
          .encode(jsonEncode(long.sublist(long.length - saved.length - 1)))
          .length,
      greaterThan(60000),
    );
    expect(
      recentHistory([
        {'b': 'я' * 30000},
      ]),
      isEmpty,
    );
  });

  testWidgets('search reaches the oldest text, scoped to this chat', (
    tester,
  ) async {
    var removed = false;
    Widget view(List<HistoryRow> items) => MaterialApp(
      home: Scaffold(
        body: ListView(
          children: [
            HistoryView(
              key: ObjectKey(items),
              rows: items,
              temporary: true,
              remove: () => removed = true,
            ),
          ],
        ),
      ),
    );
    await tester.pumpWidget(view(rows));
    expect(find.text('Текст 204'), findsOneWidget);
    expect(find.text('Первое сообщение'), findsNothing);
    await tester.enterText(find.byType(TextField), 'ПЕРВОЕ');
    await tester.pumpAndSettle();
    expect(find.text('Первое сообщение'), findsOneWidget);
    await tester.pumpWidget(
      view([
        {'s': 1, 'mine': true, 'b': 'Другой чат'},
      ]),
    );
    await tester.pumpAndSettle();
    expect(find.text('Другой чат'), findsOneWidget);
    expect(find.text('Первое сообщение'), findsNothing);
    expect(find.text('ПЕРВОЕ'), findsNothing);
    await tester.tap(find.text('Убрать архивную копию из чата'));
    expect(removed, isTrue);
  });
}
