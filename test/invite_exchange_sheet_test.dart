import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/peers_invite.dart';
import 'package:xveil/features/contacts/invite_exchange_sheet.dart';
import 'package:xveil/l10n/app_localizations.dart';

const _inviteA =
    'veil:bootstrap?pk=l/Mxk9sBuZDJh9fAFU/O0a+6vglkoE1bneO0K+OFwgM=&t=tcp://127.0.0.1:9100&a=ed25519&nc=AYX/vg==';
const _inviteB =
    'veil:bootstrap?pk=UmYafaeNyllMnwNeeDbSwuqzZAXlj0YGFwCTiQkCdxo=&t=tcp://127.0.0.1:9101&a=ed25519&nc=AJPSqQ==';
const _nodeIdB =
    '75cb65f33601923fe0ee3b5ec039eec6a1a9b5fd066d5854892d95e0f55eea79';

Widget _host(Widget child) => MaterialApp(
  localizationsDelegates: AppL10n.localizationsDelegates,
  supportedLocales: AppL10n.supportedLocales,
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

void main() {
  testWidgets('Yggdrasil address needs opt-in for QR, link and clipboard', (
    tester,
  ) async {
    final direct = _inviteA.replaceFirst('127.0.0.1', '[201::1]');
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(
      _host(
        InviteExchangeSheet(
          myInvite: _inviteA,
          yggInvite: direct,
          onAddContact: (_) {},
        ),
      ),
    );
    Future<void> checkQr(String text) async {
      final view = find.byType(QrImageView);
      final paint = tester.widget<CustomPaint>(
        find.descendant(of: view, matching: find.byType(CustomPaint)),
      );
      final actual = paint.painter! as QrPainter;
      final expected = QrPainter(
        data: text,
        version: QrVersions.auto,
        gapless: true,
      );
      await tester.runAsync(() async {
        final image = await actual.toImageData(240);
        final reference = await expected.toImageData(240);
        expect(image!.buffer.asUint8List(), reference!.buffer.asUint8List());
      });
    }

    await checkQr(_inviteA);
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    await checkQr(direct);
    await tester.ensureVisible(find.text('Show contact link'));
    await tester.tap(find.text('Show contact link'));
    await tester.pumpAndSettle();
    expect(find.text(direct), findsOneWidget);
    final copy = find.text('Copy my invite');
    await tester.ensureVisible(copy);
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(copied, direct);
    await tester.ensureVisible(find.text('Add'));
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Share'));
    await tester.pumpAndSettle();
    await checkQr(_inviteA);
    expect(find.text(direct), findsNothing);
  });

  testWidgets('invite copy reports OS refusal and permits another attempt', (
    tester,
  ) async {
    var refuse = true;
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          if (refuse) throw PlatformException(code: 'fixture-refusal');
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(
      _host(InviteExchangeSheet(myInvite: _inviteA, onAddContact: (_) {})),
    );
    await tester.pumpAndSettle();
    final l = AppL10n.of(tester.element(find.byType(InviteExchangeSheet)));
    await tester.tap(find.text(l.inviteCopyMine));
    await tester.pumpAndSettle();
    expect(find.text(l.clipboardCopyUnconfirmed), findsOneWidget);
    expect(find.text(l.inviteCopied), findsNothing);
    expect(copied, isNull);
    refuse = false;
    await tester.tap(find.text(l.inviteCopyMine));
    await tester.pumpAndSettle();
    expect(copied, _inviteA);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('renders my invite as a QR', (tester) async {
    await tester.pumpWidget(
      _host(InviteExchangeSheet(myInvite: _inviteA, onAddContact: (_) {})),
    );
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.text('Copy my invite'), findsOneWidget);
  });

  testWidgets(
    'share starts active, link is folded, adding survives a tab switch',
    (tester) async {
      await tester.pumpWidget(
        _host(InviteExchangeSheet(myInvite: _inviteA, onAddContact: (_) {})),
      );
      expect(find.byType(TextField), findsNothing);
      expect(find.text(_inviteA), findsNothing);
      await tester.tap(find.text('Show contact link'));
      await tester.pumpAndSettle();
      expect(find.text(_inviteA), findsOneWidget);
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();
      expect(find.byType(QrImageView), findsNothing);
      await tester.enterText(find.byType(TextField), '@fixture');
      await tester.tap(find.text('Share'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '@fixture',
      );
    },
  );

  testWidgets('parsing a pasted invite fires onAddContact with the peer', (
    tester,
  ) async {
    BootstrapInvite? added;
    await tester.pumpWidget(
      _host(
        InviteExchangeSheet(myInvite: _inviteA, onAddContact: (i) => added = i),
      ),
    );

    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), _inviteB);
    final addBtn = find.widgetWithText(FilledButton, 'Add contact');
    await tester.ensureVisible(addBtn);
    await tester.pumpAndSettle();
    await tester.tap(addBtn);
    await tester.pump();

    expect(added, isNotNull);
    expect(added!.nodeId.hex, _nodeIdB);
  });

  testWidgets('invalid invite shows an error and does not add', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      _host(
        InviteExchangeSheet(myInvite: _inviteA, onAddContact: (_) => calls++),
      ),
    );

    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'not-an-invite');
    final addBtn = find.widgetWithText(FilledButton, 'Add contact');
    await tester.ensureVisible(addBtn);
    await tester.pumpAndSettle();
    await tester.tap(addBtn);
    await tester.pump();

    expect(calls, 0);
    expect(find.text('That is not a valid xVeil invite'), findsOneWidget);
  });

  testWidgets('hides the QR section when no invite is ready yet', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(InviteExchangeSheet(myInvite: null, onAddContact: (_) {})),
    );
    expect(find.byType(QrImageView), findsNothing);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(find.text('Paste their invite'), findsOneWidget);
  });

  testWidgets('a veil:peers share routes to onImportPeers, not onAddContact', (
    tester,
  ) async {
    List<BootstrapInvite>? imported;
    var contactCalls = 0;
    // Two-entry peers-share built from the known invites' fields.
    final a = BootstrapInvite.parse(_inviteA);
    final b = BootstrapInvite.parse(_inviteB);
    final shareUri = SharedPeers([a, b]).toUri();

    await tester.pumpWidget(
      _host(
        InviteExchangeSheet(
          myInvite: _inviteA,
          onAddContact: (_) => contactCalls++,
          onImportPeers: (p) => imported = p,
        ),
      ),
    );

    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), shareUri);
    final addBtn = find.widgetWithText(FilledButton, 'Add contact');
    await tester.ensureVisible(addBtn);
    await tester.pumpAndSettle();
    await tester.tap(addBtn);
    await tester.pump();

    expect(contactCalls, 0);
    expect(imported, isNotNull);
    expect(imported!.length, 2);
  });
}
