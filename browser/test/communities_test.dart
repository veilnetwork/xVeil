import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil_browser/communities.dart';

void main() {
  test('authors sharing a prefix have distinct labels in the same view', () {
    final ids = {'123456789012a000', '123456789012b000'};
    expect(authorLabel(ids, ids.first), '123456789012a');
    expect(authorLabel(ids, ids.last), '123456789012b');
  });

  testWidgets('feed orders posts across spaces and shows revisions', (
    tester,
  ) async {
    String? published;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Communities(
              onReply: (_, _) {},
              onPublish: (space) => published = space['gid'],
              spaces: [
                for (final n in [1, 2])
                  {
                    'name': 'Группа $n',
                    'desc': '',
                    'gid': 'gid$n',
                    'publish': n == 2,
                    'channels': [],
                    'messages': [],
                    'posts': [
                      {
                        'id': 'same',
                        'title': '',
                        'body': 'Запись $n',
                        'ts': n,
                        'edited': n == 2,
                        'author': '0123456789abcdef',
                        'owner': n == 1,
                        'media': [],
                      },
                    ],
                  },
              ],
            ),
          ),
        ),
      ),
    );
    for (final label in ['Сообщества собеседника', 'Лента']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    expect(find.text('Группа 2 · 0123456789ab · изменено'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Запись 2')).dy,
      lessThan(tester.getTopLeft(find.text('Запись 1')).dy),
    );
    for (final label in ['Лента', 'Группа 1', 'Группа 2']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    final compose = find.text('Написать публикацию');
    expect(compose, findsOneWidget);
    await tester.ensureVisible(compose);
    await tester.tap(compose);
    expect(published, 'gid2');
  });
  testWidgets('same-name channels keep separate messages and permissions', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(340, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final one = '12345678${'a' * 56}';
    final two = '12345678${'b' * 56}';
    final space = <String, dynamic>{
      'name': 'Друзья',
      'desc': 'Пример',
      'gid': 'group',
      'channels': [
        for (final id in [one, two]) {'name': 'чат', 'id': id},
      ],
      'messages': [
        {'channel': one, 'body': 'первый', 'owner': true},
        {'channel': two, 'body': 'второй', 'mine': true},
      ],
      'write': [two],
    };
    String? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Communities(
              spaces: [space],
              onReply: (_, channel) => selected = channel['id'],
            ),
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      await tester.ensureVisible(find.text(label));
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await tap('Сообщества собеседника');
    await tap('Друзья');
    await tap('#чат · 12345678a');
    expect(find.text('первый'), findsOneWidget);
    expect(find.text('второй'), findsNothing);
    expect(find.byIcon(Icons.reply), findsNothing);
    await tap('#чат · 12345678a');
    await tap('#чат · 12345678b');
    expect(find.text('первый'), findsNothing);
    expect(find.text('второй'), findsOneWidget);
    await tap('Ответить в #чат · 12345678b');
    expect(selected, two);
  });
}
