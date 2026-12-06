import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/features/common/safe_modal_sheet.dart';
import 'package:xveil/features/common/safe_page_padding.dart';
import 'package:xveil/features/contacts/invite_exchange_sheet.dart';
import 'package:xveil/l10n/app_localizations.dart';

const _fixtureInvite =
    'veil:bootstrap?pk=l/Mxk9sBuZDJh9fAFU/O0a+6vglkoE1bneO0K+OFwgM=&t=tcp://127.0.0.1:9100&a=ed25519&nc=AYX/vg==';
const _open = ValueKey('open-sheet');
const _button = ValueKey('last-action');

void configureView(
  WidgetTester tester, {
  required Size size,
  double top = 0,
  double bottom = 0,
  double left = 0,
  double right = 0,
}) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  final padding = FakeViewPadding(
    top: top,
    bottom: bottom,
    left: left,
    right: right,
  );
  tester.view.padding = padding;
  tester.view.viewPadding = padding;
  addTearDown(tester.view.reset);
}

Widget host(void Function(BuildContext) open) => MaterialApp(
  locale: const Locale('en'),
  localizationsDelegates: AppL10n.localizationsDelegates,
  supportedLocales: AppL10n.supportedLocales,
  home: Builder(
    builder: (context) => Scaffold(
      body: Center(
        child: FilledButton(
          key: _open,
          onPressed: () => open(context),
          child: const Text('Open'),
        ),
      ),
    ),
  ),
);

Widget lastButton() => SizedBox(
  width: double.infinity,
  height: 64,
  child: FilledButton(
    key: _button,
    onPressed: () {},
    child: const Text('Last action'),
  ),
);

Future<void> openSheet(WidgetTester tester) async {
  await tester.tap(find.byKey(_open));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('explicit page list padding keeps the final button reachable', (
    tester,
  ) async {
    configureView(tester, size: const Size(360, 800), top: 24, bottom: 48);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            appBar: AppBar(title: const Text('Settings')),
            body: ListView(
              padding: safePagePadding(context, const EdgeInsets.all(16)),
              children: [const SizedBox(height: 900), lastButton()],
            ),
          ),
        ),
      ),
    );
    await tester.scrollUntilVisible(find.byKey(_button), 250);
    // ensureVisible moves the target into the scroll viewport, which extends
    // behind the system bar on an edge-to-edge Scaffold. Scroll to the very
    // end, as the user does to reach the save button.
    await tester.drag(find.byType(ListView), const Offset(0, -350));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byKey(_button)).bottom, closeTo(736, 0.1));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'control: Flutter useSafeArea leaves the bottom action under navigation',
    (tester) async {
      configureView(tester, size: const Size(360, 800), top: 24, bottom: 48);
      await tester.pumpWidget(
        host((context) {
          showModalBottomSheet<void>(
            context: context,
            useSafeArea: true,
            builder: (_) => lastButton(),
          );
        }),
      );
      await openSheet(tester);
      expect(tester.getRect(find.byKey(_button)).bottom, greaterThan(752));
    },
  );

  for (final bottom in [0.0, 24.0, 48.0]) {
    for (final nestedSafeArea in [false, true]) {
      testWidgets(
        'bottom inset $bottom is applied exactly once (nested=$nestedSafeArea)',
        (tester) async {
          configureView(
            tester,
            size: const Size(360, 800),
            top: 24,
            bottom: bottom,
          );
          await tester.pumpWidget(
            host((context) {
              showAppModalBottomSheet<void>(
                context: context,
                builder: (_) => nestedSafeArea
                    ? SafeArea(child: lastButton())
                    : lastButton(),
              );
            }),
          );
          await openSheet(tester);
          expect(
            tester.getRect(find.byKey(_button)).bottom,
            closeTo(800 - bottom, 0.1),
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('tall sheet in landscape stays inside all system insets', (
    tester,
  ) async {
    configureView(
      tester,
      size: const Size(800, 360),
      top: 24,
      bottom: 32,
      left: 40,
      right: 50,
    );
    const scroll = ValueKey('sheet-scroll');
    await tester.pumpWidget(
      host((context) {
        showAppModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          builder: (_) => SingleChildScrollView(
            key: scroll,
            child: Column(
              children: [const SizedBox(height: 600), lastButton()],
            ),
          ),
        );
      }),
    );
    await openSheet(tester);
    final viewport = tester.getRect(find.byKey(scroll));
    expect(viewport.top, greaterThanOrEqualTo(24));
    expect(viewport.bottom, lessThanOrEqualTo(328));
    expect(viewport.left, greaterThanOrEqualTo(40));
    expect(viewport.right, lessThanOrEqualTo(750));
    await tester.ensureVisible(find.byKey(_button));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byKey(_button)).bottom, lessThanOrEqualTo(328));
    expect(tester.takeException(), isNull);
  });

  testWidgets('actual invite tabs clear navigation and the software keyboard', (
    tester,
  ) async {
    configureView(tester, size: const Size(360, 800), top: 24, bottom: 48);
    String? added;
    await tester.pumpWidget(
      host((context) {
        showAppModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          showDragHandle: true,
          builder: (_) => InviteExchangeSheet(
            myInvite: _fixtureInvite,
            onAddContact: (_) {},
            onAddNickname: (name) => added = name,
          ),
        );
      }),
    );
    await openSheet(tester);
    final details = find.text('Identity details');
    await tester.ensureVisible(details);
    await tester.pumpAndSettle();
    expect(tester.getRect(details).bottom, lessThanOrEqualTo(752));
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    final button = find.widgetWithText(FilledButton, 'Add contact');
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    expect(tester.getRect(button).bottom, lessThanOrEqualTo(752));
    // Android replaces the bottom padding with the IME inset. A form already
    // handling viewInsets must not get a second keyboard-sized spacer.
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.enterText(find.byType(TextField), '@fixture');
    await tester.pumpAndSettle();
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    expect(tester.getRect(button).bottom, lessThanOrEqualTo(480));
    await tester.tap(button);
    await tester.pump();
    expect(added, 'fixture');
    expect(tester.takeException(), isNull);
  });
}
