import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil_browser/communities.dart';

void main() {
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
