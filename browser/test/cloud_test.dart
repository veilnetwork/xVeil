import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil_browser/cloud.dart';

void main() {
  testWidgets('cloud navigates by ID and resets when a folder disappears', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(340, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final rows = <Map<String, dynamic>>[
      for (final id in ['a', 'b']) {'id': id, 'name': 'Фото', 'type': 'folder'},
      {
        'id': 'item',
        'parent': 'b',
        'type': 'file',
        'size': 128,
        'name': 'image.png',
        'cid': '1' * 64,
        'source': 'device',
      },
      {
        'id': 'other',
        'parent': 'b',
        'type': 'file',
        'size': 128,
        'name': 'missing.png',
        'cid': '2' * 64,
      },
    ];
    String? requested;
    String? upload;
    String? folder;
    Future<void> render() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                PersonalCloud(
                  rows: rows,
                  downloading: null,
                  upload: (parent, old) => upload = '$parent/${old?['id']}',
                  createFolder: (parent, name) => folder = '$parent/$name',
                  download: (id, cid) => requested = '$id/$cid',
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await render();
    await tester.tap(find.text('Личное облако'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Фото').last);
    await tester.pumpAndSettle();
    expect(find.text('image.png'), findsOneWidget);
    expect(
      find.textContaining('Нет подтверждённого источника'),
      findsOneWidget,
    );
    await tester.tap(find.text('Загрузить файл'));
    expect(upload, 'b/null');
    await tester.tap(find.text('Заменить файл').first);
    expect(upload, 'b/item');
    await tester.tap(find.text('Новая папка'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Договоры');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Создать'));
    await tester.pumpAndSettle();
    expect(folder, 'b/Договоры');
    expect(requested, isNull);
    await tester.tap(find.byIcon(Icons.download));
    expect(requested, 'item/${'1' * 64}');
    rows.removeWhere((r) => r['id'] == 'b');
    await render();
    expect(find.text('На уровень выше'), findsNothing);
    expect(find.text('Фото'), findsOneWidget);
    expect(find.byIcon(Icons.download), findsNothing);
  });
}
