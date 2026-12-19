import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil_browser/communities.dart';
import 'package:xveil_browser/editor_dialogs.dart';
import 'package:xveil_browser/reaction_value.dart';

void main() {
  test('one emoji can include modifiers, flags or joined characters', () {
    for (final emoji in ['🧑🏽‍💻', '🇦🇲', '❤️', '1️⃣']) {
      expect(validReactionEmoji(emoji), isTrue);
    }
    for (final text in ['', 'hi', '👍👍', '👍\u202e', '🔥\n']) {
      expect(validReactionEmoji(text), isFalse);
    }
  });
  const comment = {'id': 'reply', 'revision': 1};
  const post = {
    'id': 'post',
    'revision': 2,
    'comments': [comment],
  };
  const space = <String, dynamic>{
    'gid': 'group',
    'audience': 'original',
    'posts': [post],
    'rights': {
      'write': ['channel'],
      'comment': true,
      'publish': true,
      'removePost': true,
    },
  };
  test(
    'each community operation is scoped to its exact authority and target',
    () {
      const drafts = [
        CommunityDraft(space, channel: {'id': 'channel'}),
        CommunityDraft(space),
        CommunityDraft(space, original: post),
        CommunityDraft(space, original: post, deleting: true),
        CommunityDraft(space, discussion: post),
        CommunityDraft(space, discussion: post, original: comment),
        CommunityDraft(space, discussion: post, replyingTo: comment),
      ];
      for (final d in drafts) {
        expect(d.ready(space), isFalse);
        expect(d.ready({...space, ...space['rights'] as Map}), isTrue);
        expect(d.matches(space), isTrue);
        expect(d.matches({...space, 'gid': 'unrelated'}), isFalse);
        expect(d.matches({...space, 'audience': 'changed'}), isFalse);
        expect(d.matches({...space, 'rights': {}}), isFalse);
      }
      expect(
        drafts[0].matches({
          ...space,
          'rights': {
            'write': ['other'],
          },
        }),
        isFalse,
      );
      expect(
        drafts[2].matches({
          ...space,
          'posts': [
            {...post, 'revision': 3},
          ],
        }),
        isFalse,
      );
      expect(
        drafts[3].matches({
          ...space,
          'rights': {'removePost': true},
        }),
        isTrue,
      );
      expect(drafts[4].matches({...space, 'posts': []}), isFalse);
      final removed = {
        ...space,
        'posts': [
          {...post, 'comments': []},
        ],
      };
      expect(drafts[5].matches(removed), isFalse);
      expect(drafts[6].matches(removed), isFalse);
      final changedVisibility = {
        ...space,
        'posts': [
          {
            ...post,
            'comments': [
              {...comment, 'public': true},
            ],
          },
        ],
      };
      expect(drafts[5].matches(changedVisibility), isFalse);
      expect(drafts[6].matches(changedVisibility), isFalse);
    },
  );
  testWidgets(
    'a pending edit survives missing sessions but closes on membership change',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Text('Сообщество'))),
      );
      final dialogs = EditorDialogs();
      const draft = CommunityDraft(space, discussion: post, original: comment);
      final answer = dialogs.show<String>(
        context: tester.element(find.byType(Scaffold)),
        matches: draft.matches,
        builder: (_) => const AlertDialog(content: Text('Черновик')),
      );
      await tester.pumpAndSettle();
      expect(
        dialogs.reconcile([
          {
            ...space,
            'missing': ['peer'],
            'comment': false,
          },
        ]),
        isFalse,
      );
      await tester.pumpAndSettle();
      expect(find.text('Черновик'), findsOneWidget);
      expect(
        dialogs.reconcile([
          {...space, 'audience': 'replacement'},
        ]),
        isTrue,
      );
      await tester.pumpAndSettle();
      expect(await answer, isNull);
      expect(find.text('Черновик'), findsNothing);
    },
  );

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
    bool? sentPublic;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Communities(
              onReply: (_, _) {},
              onReaction: (_, kind, item, emoji, previous, publish) =>
                  sentPublic = publish,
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
                    'react': n == 2,
                    'publish': n == 2,
                    'comment': n == 2,
                    'channels': [],
                    'messages': [],
                    'posts': [
                      {
                        'id': 'same',
                        'public': n == 2,
                        if (n == 2)
                          'comments': [
                            {
                              'author': '0123456789abfedc',
                              'body': 'Комментарий',
                              'public': true,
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
                        if (n == 2)
                          'reactions': [
                            {'emoji': '🔥', 'count': 2, 'mine': true},
                          ],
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
    expect(find.text('🔥 · 2'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Ваша реакция')), findsOneWidget);
    expect(find.text('Группа 2 · 0123456789abc · изменено'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Запись 2')).dy,
      lessThan(tester.getTopLeft(find.text('Запись 1')).dy),
    );
    for (final publish in [true, false]) {
      final picker = find.byTooltip('Реакция');
      await tester.ensureVisible(picker);
      await tester.tap(picker);
      await tester.pumpAndSettle();
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse,
      );
      if (publish) {
        await tester.tap(find.text('Публичная реакция'));
        await tester.pumpAndSettle();
        expect(find.textContaining('за пределами сообщества'), findsOneWidget);
      }
      await tester.tap(find.text('👏'));
      await tester.pumpAndSettle();
      expect(sentPublic, publish);
    }
    await tester.tap(find.text('Комментарии · 2'));
    await tester.pumpAndSettle();
    expect(find.text('Комментарий'), findsOneWidget);
    expect(find.text('0123456789abf · публично'), findsOneWidget);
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
                            if (n == 2)
                              'reactions': [
                                {'emoji': '🔥', 'count': 2, 'mine': true},
                              ],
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

  testWidgets('opening a missing member requires an explicit choice', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(340, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final first = 'a' * 64;
    final second = '${'a' * 63}b';
    String? selected;
    final group = <String, dynamic>{
      'name': 'Клуб',
      'desc': '',
      'gid': 'club',
      'channels': [],
      'missing': [first, second],
    };
    Future<void> render(Map<String, dynamic> item) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Communities(
                spaces: [item],
                onReply: (_, _) {},
                onOpenMember: (space, id) {
                  expect(space, same(group));
                  selected = id;
                },
              ),
            ),
          ),
        ),
      );
    }

    await render(group);
    for (final title in [
      'Сообщества собеседника',
      'Клуб',
      'Нужно проверить чаты · 2',
    ]) {
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
    }
    expect(selected, isNull);
    expect(find.text(second), findsOneWidget);
    final open = find.byTooltip('Проверить ключ и открыть чат').last;
    await tester.ensureVisible(open);
    await tester.tap(open);
    expect(selected, second);
    await render({...group, 'tooLarge': true});
    await tester.pumpAndSettle();
    expect(find.textContaining('до 64 участников'), findsOneWidget);
    expect(find.byTooltip('Проверить ключ и открыть чат'), findsNothing);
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
      'react': true,
      'desc': 'Пример',
      'gid': 'group',
      'channels': [
        {'name': 'чат', 'id': one},
        {'name': 'Команда', 'kind': 'category', 'id': 'folder'},
        {'name': 'чат', 'id': two, 'category': 'folder'},
        {'name': 'Секрет', 'id': 'private', 'protected': true},
      ],
      'messages': [
        {
          'channel': one,
          'body': 'первый',
          'owner': true,
          'reactions': [
            {'emoji': '👍', 'count': 1, 'mine': false},
          ],
        },
        {'channel': two, 'body': 'второй', 'mine': true},
        {
          'channel': 'private',
          'protected': true,
          'body': 'для участников',
          'owner': true,
          'attachment': {
            'reference': true,
            'channelId': 'ab' * 32,
            'channelEpoch': 1,
            'name': 'private.bin',
            'cid': 'cd' * 32,
          },
        },
      ],
      'write': [two, 'private'],
      'protectedReact': ['private'],
    };
    String? selected;
    String? reaction;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Communities(
              spaces: [space],
              onReaction: (_, kind, item, emoji, previous, publish) =>
                  reaction = "$kind:${item['channel']}:$emoji:$previous",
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
    await tap('Команда');
    expect(find.text('#чат · 12345678b'), findsNothing);
    expect(find.text('#чат · 12345678a'), findsOneWidget);
    await tap('Команда');
    await tap('#чат · 12345678a');
    expect(find.text('первый'), findsOneWidget);
    expect(find.text('👍 · 1'), findsOneWidget);
    final picker = find.byTooltip('Реакция');
    await tester.ensureVisible(picker);
    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tap('🔥');
    expect(reaction, 'message:$one:🔥:null');
    expect(find.text('второй'), findsNothing);
    expect(find.byIcon(Icons.reply), findsNothing);
    await tap('#чат · 12345678a');
    await tap('#чат · 12345678b');
    expect(find.text('первый'), findsNothing);
    expect(find.text('второй'), findsOneWidget);
    await tap('Ответить в #чат · 12345678b');
    expect(selected, two);
    await tap('#чат · 12345678b');
    expect(find.byIcon(Icons.lock_outline), findsOneWidget);
    await tap('#Секрет');
    expect(find.text('для участников'), findsOneWidget);
    expect(find.text('Запросить private.bin'), findsOneWidget);
    await tester.ensureVisible(picker);
    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tap('🔥');
    expect(reaction, 'message:private:🔥:null');
    await tap('Ответить в #Секрет');
    expect(selected, 'private');
  });
}
