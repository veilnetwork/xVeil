import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/features/chat/cancelable_download_progress.dart';
import 'package:xveil/l10n/app_localizations.dart';

void main() {
  testWidgets('progress ring exposes and invokes the centre cancel action', (
    tester,
  ) async {
    var cancelled = false;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        home: Scaffold(
          body: Center(
            child: CancelableDownloadProgress(
              progress: 0.42,
              onCancel: () => cancelled = true,
            ),
          ),
        ),
      ),
    );

    expect(find.byIcon(Icons.close_rounded), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close_rounded));
    expect(cancelled, isTrue);
  });

  testWidgets('paused download offers separate continue and cancel actions', (
    tester,
  ) async {
    final actions = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        home: Scaffold(
          body: CancelableDownloadProgress(
            progress: null,
            paused: true,
            onCancel: () => actions.add('cancel'),
            onResume: () => actions.add('resume'),
          ),
        ),
      ),
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byTooltip('Download paused'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.pause_circle_outline));
    await tester.pumpAndSettle();
    expect(actions, isEmpty);
    await tester.tap(find.text('Continue downloading'));
    await tester.pumpAndSettle();
    expect(actions, ['resume']);
    await tester.tap(find.byIcon(Icons.pause_circle_outline));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(actions, ['resume', 'cancel']);
  });
}
