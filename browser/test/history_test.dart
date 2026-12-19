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
              remove: () => removed = true,
              download: (_, _) => fail("unexpected download"),
            ),
          ],
        ),
      ),
    );
    await tester.pumpWidget(view(rows));
    await tester.tap(find.text('Из архива · 205'));
    await tester.pumpAndSettle();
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
    await tester.tap(find.text('Из архива · 1'));
    await tester.pumpAndSettle();
    expect(find.text('Другой чат'), findsOneWidget);
    expect(find.text('Первое сообщение'), findsNothing);
    expect(find.text('ПЕРВОЕ'), findsNothing);
    await tester.tap(find.text('Убрать архивную копию из чата'));
    expect(removed, isTrue);
  });
  testWidgets(
    'a repeated file downloads once per tap, even if its first message is filtered out',
    (tester) async {
      final downloads = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                HistoryView(
                  rows: [
                    {
                      's': 1,
                      'b': '',
                      'mine': false,
                      'file': {
                        'id': 'shared',
                        'name': 'photo.jpg',
                        'data': 'AQID',
                      },
                    },
                    {
                      's': 2,
                      'b': 'again',
                      'mine': true,
                      'file': {'id': 'shared', 'name': 'photo.jpg'},
                    },
                    {
                      's': 3,
                      'b': '',
                      'mine': false,
                      'file': {'id': 'missing', 'name': 'other.jpg'},
                    },
                  ],
                  remove: () {},
                  download: (name, data) => downloads.add('$name/$data'),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.text('Из архива · 3'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Файла нет в архиве'), findsOneWidget);
      expect(find.byTooltip('Скачать вложение'), findsNWidgets(2));
      await tester.enterText(find.byType(TextField), 'PHOTO');
      await tester.pumpAndSettle();
      expect(find.byTooltip('Скачать вложение'), findsNWidgets(2));
      await tester.enterText(find.byType(TextField), 'again');
      await tester.pumpAndSettle();
      expect(downloads, isEmpty);
      await tester.tap(find.byTooltip('Скачать вложение'));
      expect(downloads, ['photo.jpg/AQID']);
    },
  );
}
