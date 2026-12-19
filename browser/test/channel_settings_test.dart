import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil_browser/channel_settings.dart';

void main() {
  testWidgets(
    'channel admin choices and confirmation retain the exact channel',
    (tester) async {
      Map? submitted;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Builder(
                builder: (context) => ChannelSettings(
                  channels: [
                    for (final id in ['00000001', '00000002', '00000003'])
                      {
                        'cid': id,
                        'name': 'Общий',
                        'desc': 'Пример',
                        'default': id.endsWith('1'),
                        'archived': id.endsWith('3'),
                      },
                  ],
                  change: (action, channel) async {
                    submitted = await showDialog<Map>(
                      context: context,
                      builder: (_) => ChannelDialog(
                        action: action,
                        channel: channel,
                        space: 'Команда',
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> tap(Finder item) async {
        await tester.ensureVisible(item);
        await tester.tap(item);
        await tester.pumpAndSettle();
      }

      await tap(find.text('Управление каналами'));
      await tap(find.text('Создать текстовый канал'));
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tester.enterText(find.byType(TextFormField).first, '  Работа  ');
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).last, '🚀' * 513);
      await tester.pumpAndSettle();
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tester.enterText(find.byType(TextFormField).last, '');
      await tester.pumpAndSettle();
      await tap(find.text('Создать'));
      expect(submitted, {
        'action': 'create',
        'name': 'Работа',
        'description': '',
      });
      final actions = find.byTooltip('Действия с каналом');
      await tap(actions.first);
      expect(find.text('В архив'), findsNothing);
      await tap(find.text('Изменить'));
      await tap(find.text('Отмена'));
      expect(submitted, isNull);
      await tap(actions.at(1));
      await tap(find.text('В архив'));
      await tap(find.text('В архив'));
      expect(submitted, {'action': 'archive', 'id': '00000002'});
      await tap(actions.last);
      expect(find.text('Изменить'), findsNothing);
      await tap(find.text('Вернуть из архива'));
      await tap(find.text('Вернуть из архива'));
      expect(submitted, {'action': 'restore', 'id': '00000003'});
    },
  );
}
