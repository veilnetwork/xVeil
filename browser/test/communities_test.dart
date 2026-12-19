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
    String? commented;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Communities(
              onReply: (_, _) {},
              onPublish: (space) => published = space['gid'],
              onCommentAction: (_, _, c, action) =>
                  commented = "$action:${c['id']}",
              onComment: (space, p) => commented = "${space['gid']}:${p['id']}",
              spaces: [
                for (final n in [1, 2])
                  {
                    'name': 'Группа $n',
                    'desc': '',
                    'gid': 'gid$n',
                    'publish': n == 2,
                    'comment': n == 2,
                    'channels': [],
                    'messages': [],
                    'posts': [
                      {
                        'id': 'same',
                        if (n == 2)
                          'comments': [
                            {
                              'author': '0123456789abfedc',
                              'body': 'Комментарий',
                              'id': 'other',
                            },
                            {
                              'body': 'Мой ответ',
                              'author': 'abcdef',
                              'mine': true,
                              'replyTo': 'other',
                              'id': 'self',
                              'revision': 2,
                            },
                          ],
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
    expect(find.text('Группа 2 · 0123456789abc · изменено'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Запись 2')).dy,
      lessThan(tester.getTopLeft(find.text('Запись 1')).dy),
    );
    await tester.tap(find.text('Комментарии · 2'));
    await tester.pumpAndSettle();
    expect(find.text('Комментарий'), findsOneWidget);
    expect(find.text('0123456789abf'), findsOneWidget);
    expect(find.text('↪ Комментарий'), findsOneWidget);
    final actions = find.byTooltip('Действия с комментарием');
    await tester.ensureVisible(actions.first);
    await tester.tap(actions.first);
    await tester.pumpAndSettle();
    expect(find.text('Удалить'), findsNothing);
    expect(find.text('Изменить'), findsNothing);
    await tester.tap(find.text('Ответить'));
    await tester.pumpAndSettle();
    expect(commented, 'reply:other');
    await tester.ensureVisible(actions.last);
    await tester.tap(actions.last);
    await tester.pumpAndSettle();
    expect(find.text('Удалить'), findsOneWidget);
    await tester.tap(find.text('Изменить'));
    await tester.pumpAndSettle();
    expect(commented, 'edit:self');
    await tester.ensureVisible(find.text('Комментировать'));
    await tester.tap(find.text('Комментировать'));
    expect(commented, 'gid2:same');
    await tester.ensureVisible(find.text('Лента'));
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
  testWidgets(
    'only my current revision has actions and removal survives write restrictions',
    (tester) async {
      String? action;
      Future<void> tap(Finder item) async {
        await tester.ensureVisible(item);
        await tester.tap(item);
        await tester.pumpAndSettle();
      }

      for (final allowed in [true, false]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: Communities(
                  key: ValueKey(allowed),
                  onReply: (_, _) {},
                  onEdit: (_, p) => action = 'edit:${p['revision']}',
                  onDelete: (_, p) => action = 'delete:${p['revision']}',
                  spaces: [
                    {
                      'gid': 'gid',
                      'name': 'Сообщество',
                      'desc': '',
                      'channels': [],
                      'publish': allowed,
                      'removePost': true,
                      'posts': [
                        for (final n in [0, 1])
                          {
                            'id': 'a$n',
                            'title': '',
                            'body': 'Запись $n',
                            'media': [],
                            'ts': n,
                            'author': 'author$n',
                            if (n == 1) 'revision': 3,
                          },
                      ],
                    },
                  ],
                ),
              ),
            ),
          ),
        );
        await tap(find.text('Сообщества собеседника'));
        await tap(find.text('Лента'));
        final menu = find.byTooltip('Действия с публикацией');
        expect(menu, findsOneWidget);
        await tap(menu);
        if (allowed) {
          await tap(find.text('Изменить'));
          expect(action, 'edit:3');
          await tap(menu);
        } else {
          expect(find.text('Изменить'), findsNothing);
        }
        action = null;
        await tap(find.text('Удалить'));
        expect(action, 'delete:3');
      }
    },
  );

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
