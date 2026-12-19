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
    Map<String, dynamic>? change;
    var opened = false;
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
                  editEntry: (data) => change = data,
                  openMedia: () => opened = true,
                  saveTrash: (row) => requested = row['id'],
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
    await tester.tap(find.text('Медиа облака'));
    expect(opened, isTrue);
    await tester.tap(find.text('Фото').last);
    await tester.pumpAndSettle();
    expect(find.text('image.png'), findsOneWidget);
    expect(
      find.textContaining('Нет подтверждённого источника'),
      findsOneWidget,
    );
    await tester.tap(find.text('Загрузить файл'));
    expect(upload, 'b/null');
    Future<void> fileMenu() async {
      await tester.tap(find.byTooltip('Действия с файлом').first);
      await tester.pumpAndSettle();
      expect(find.text('Удалить папку'), findsNothing);
    }

    await fileMenu();
    await tester.tap(find.text('Переименовать'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'new.png');
    await tester.pump();
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(change?['operation'], 'rename');
    expect(change?['folder'], false);
    expect(change?['name'], 'new.png');
    expect(change?['replace']?['id'], 'item');
    await fileMenu();
    await tester.tap(find.text('Переместить'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(SimpleDialogOption).first);
    await tester.pumpAndSettle();
    expect(change?['operation'], 'move');
    expect(change?['parent'], isNull);
    await fileMenu();
    await tester.tap(find.text('Заменить файл'));
    await tester.pumpAndSettle();
    expect(upload, 'b/item');
    await fileMenu();
    await tester.tap(find.text('В корзину'));
    await tester.pumpAndSettle();
    expect(change?['operation'], 'move');
    await tester.tap(find.text('В корзину'));
    await tester.pumpAndSettle();
    expect(change?['operation'], 'trash');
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
    rows.add({
      'type': 'trash',
      'name': 'trash.bin',
      'id': 'old',
      'restorable': true,
    });
    await render();
    expect(find.text('trash.bin'), findsNothing);
    await tester.tap(find.text('Корзина · 1'));
    await tester.pumpAndSettle();
    expect(find.text('trash.bin'), findsOneWidget);
    await tester.tap(find.byTooltip('Действия в корзине'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Скачать копию'));
    await tester.pumpAndSettle();
    expect(requested, 'old');
    await tester.tap(find.byTooltip('Действия в корзине'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Восстановить'));
    await tester.pumpAndSettle();
    expect(change?['operation'], 'restore');
    await tester.tap(find.byTooltip('Действия в корзине'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Удалить навсегда'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(change?['operation'], 'restore');
    expect(find.byIcon(Icons.download), findsNothing);
  });

  testWidgets(
    'folder actions keep the exact version, exclude descendants and confirm removal',
    (tester) async {
      final rows = <Map<String, dynamic>>[
        {'id': 'a', 'name': 'А', 'type': 'folder', 'revision': 2},
        {'id': 'b', 'name': 'Б', 'type': 'folder'},
        {'id': 'c', 'name': 'В', 'type': 'folder', 'parent': 'a'},
      ];
      final calls = <Map<String, dynamic>>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                PersonalCloud(
                  rows: rows,
                  downloading: null,
                  download: (_, _) {},
                  editEntry: calls.add,
                ),
              ],
            ),
          ),
        ),
      );
      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.text('Личное облако'));
      Future<void> choose(String label) async {
        await tap(find.byTooltip('Действия с папкой').first);
        await tap(find.text(label));
      }

      await choose('Переименовать');
      await tester.enterText(find.byType(TextFormField), 'Документы');
      await tester.pump();
      await tap(find.text('Сохранить'));
      expect(calls.single['replace'], same(rows.first));
      expect(calls.single['name'], 'Документы');
      await choose('Переместить');
      expect(find.byType(SimpleDialogOption), findsOneWidget);
      await tap(find.byType(SimpleDialogOption));
      expect(calls.last['parent'], 'b');
      await choose('Удалить папку');
      await tap(find.text('Отмена'));
      expect(calls, hasLength(2));
      await choose('Удалить папку');
      await tap(find.text('Удалить'));
      expect(calls.map((r) => r['operation']), ['rename', 'move', 'delete']);
    },
  );
}
