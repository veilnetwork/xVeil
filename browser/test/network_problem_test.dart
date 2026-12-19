import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil_browser/network_problem.dart';

void main() {
  test(
    'Discovery, transport and identity failures have distinct explanations',
    () {
      for (final pinned in [true, false]) {
        final reasons = {
          for (final code in [
            'empty',
            'relays',
            'offline',
            'disconnected',
            'silent',
            'interrupted',
            'unverified',
            'retrying',
          ])
            networkReason(code, pinned: pinned),
        };
        expect(reasons, hasLength(8));
        expect(reasons, isNot(contains(null)));
        expect(networkReason('online', pinned: pinned), isNull);
        expect(networkReason('published', pinned: pinned), isNull);
      }
      expect(networkReason('empty', pinned: true), contains('ID'));
      expect(networkReason('empty', pinned: false), isNot(contains('ID')));
      expect(networkReason('rejected', pinned: true), contains('владельцем'));
    },
  );

  testWidgets(
    'Only a retrying session offers to stop and edit on narrow screens',
    (tester) async {
      var stopped = false;
      for (final retry in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: SizedBox(
                  width: 280,
                  child: NetworkProblem(
                    reason: networkReason('interrupted', pinned: true)!,
                    stop: retry ? () => stopped = true : null,
                  ),
                ),
              ),
            ),
          ),
        );
        expect(
          find.textContaining('ответы перестали приходить'),
          findsOneWidget,
        );
        expect(find.byType(TextButton), retry ? findsOneWidget : findsNothing);
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.byType(TextButton));
      expect(stopped, isTrue);
    },
  );
}
