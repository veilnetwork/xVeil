import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/api/text_submission.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/inline_custom_emoji.dart';
import 'package:xveil/features/common/safe_modal_sheet.dart';
import 'package:xveil/features/network/share_link_sheet.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/messaging.dart';

final _peer = NodeId.fromHex('12' * 32);

class _Sender implements MessagingService {
  _Sender({this.stored = false, this.sent = false, this.throws = false});
  final bool stored;
  final bool sent;
  final bool throws;
  int calls = 0;

  @override
  Future<bool> sendText(
    NodeId dst,
    String text, {
    String? replyToId,
    String? forwardedFrom,
    List<InlineCustomEmoji> customEmoji = const [],
    void Function()? onStored,
  }) async {
    calls++;
    if (stored) onStored?.call();
    if (throws) throw StateError('send failed');
    return sent;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _App extends AppController {
  bool _valid = true;
  @override
  AppState build() => const AppState(AppPhase.ready);

  @override
  bool holdsIdentity(IdentityLease lease) =>
      _valid && super.holdsIdentity(lease);

  void retire() {
    _valid = false;
    state = const AppState(AppPhase.locked);
  }
}

void main() {
  test(
    'API result distinguishes rejection, retention and submission',
    () async {
      expect(
        await submitApiText(() => _Sender(), _peer.hex, 'hello'),
        contains('not sent'),
      );
      expect(
        await submitApiText(() => _Sender(stored: true), _peer.hex, 'hello'),
        contains('saved locally'),
      );
      expect(
        await submitApiText(
          () => _Sender(stored: true, throws: true),
          _peer.hex,
          'hello',
        ),
        contains('saved locally'),
      );
      expect(
        await submitApiText(
          () => _Sender(stored: true, sent: true),
          _peer.hex,
          'hello',
        ),
        isNull,
      );
      final sender = _Sender();
      expect(
        await submitApiText(() => sender, 'invalid', 'hello'),
        'invalid peer',
      );
      expect(sender.calls, 0);
    },
  );

  Future<ProviderContainer> host(
    WidgetTester tester,
    _Sender sender, {
    Stream<List<Conversation>>? contacts,
  }) async {
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        appControllerProvider.overrideWith(_App.new),
        messagingServiceProvider.overrideWithValue(sender),
        conversationsProvider.overrideWith(
          (_) =>
              contacts ??
              Stream.value([
                Conversation(
                  peer: Contact(nodeId: _peer, name: 'Fixture recipient'),
                ),
              ]),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => const ShareLinkSheet(
                    title: 'Share fixture',
                    hint: 'Fixture link',
                    uri: 'fixture://link',
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return container;
  }

  Future<AppL10n> choose(WidgetTester tester) async {
    final l = AppL10n.of(tester.element(find.byType(ShareLinkSheet)));
    await tester.tap(find.text(l.oproxyShareSend));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
    await tester.pumpAndSettle();
    expect(find.text('Fixture recipient'), findsOneWidget);
    return l;
  }

  for (final (name, stored, sent, throws) in [
    ('refused', false, false, false),
    ('unconfirmed', true, false, false),
    ('exception after storage', true, false, true),
    ('submitted', true, true, false),
  ]) {
    testWidgets('link share reports $name accurately', (tester) async {
      final sender = _Sender(stored: stored, sent: sent, throws: throws);
      await host(tester, sender);
      final l = await choose(tester);
      await tester.tap(find.text('Fixture recipient'));
      await tester.pumpAndSettle();
      expect(sender.calls, 1);
      if (sent) {
        expect(
          find.text(l.oproxyShareSent('Fixture recipient')),
          findsOneWidget,
        );
        expect(find.byType(ShareLinkSheet), findsNothing);
      } else {
        expect(find.text(l.oproxyShareSent('Fixture recipient')), findsNothing);
        if (stored) {
          expect(find.text(l.oproxyShareSendUnconfirmed), findsOneWidget);
          expect(find.byType(ShareLinkSheet), findsNothing);
        } else {
          expect(find.text(l.oproxyShareSendRefused), findsOneWidget);
          expect(find.byType(ShareLinkSheet), findsOneWidget);
        }
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('a failed contact-list read is not an empty contact list', (
    tester,
  ) async {
    final sender = _Sender();
    await host(
      tester,
      sender,
      contacts: Stream.error(StateError('read failed')),
    );
    final l = AppL10n.of(tester.element(find.byType(ShareLinkSheet)));
    await tester.tap(find.text(l.oproxyShareSend));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
    await tester.pumpAndSettle();
    expect(find.text(l.errorLoadFailed), findsOneWidget);
    expect(find.text(l.oproxyShareNoContacts), findsNothing);
    expect(sender.calls, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a contact revoked while the picker is open is not sent to', (
    tester,
  ) async {
    final sender = _Sender(sent: true);
    final contacts = StreamController<List<Conversation>>.broadcast();
    addTearDown(contacts.close);
    try {
      await host(tester, sender, contacts: contacts.stream);
      contacts.add([
        Conversation(
          peer: Contact(nodeId: _peer, name: 'Fixture recipient'),
        ),
      ]);
      await tester.pumpAndSettle();
      final l = await choose(tester);
      contacts.add([
        Conversation(
          peer: Contact(
            nodeId: _peer,
            name: 'Fixture recipient',
            status: ContactStatus.blocked,
          ),
        ),
      ]);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fixture recipient'));
      await tester.pumpAndSettle();
      expect(sender.calls, 0);
      expect(find.text(l.oproxyShareNotAccepted), findsOneWidget);
      expect(find.byType(ShareLinkSheet), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a stalled contact list yields a bounded visible error', (
    tester,
  ) async {
    final sender = _Sender();
    final contacts = StreamController<List<Conversation>>.broadcast();
    addTearDown(contacts.close);
    try {
      await host(tester, sender, contacts: contacts.stream);
      final l = AppL10n.of(tester.element(find.byType(ShareLinkSheet)));
      await tester.tap(find.text(l.oproxyShareSend));
      await tester.pump();
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(sender.calls, 0);
      expect(find.text(l.errorLoadFailed), findsOneWidget);
      expect(find.text(l.oproxyShareNoContacts), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets(
    'retiring the identity dismisses the old link and recipient picker',
    (tester) async {
      final sender = _Sender(sent: true);
      final container = await host(tester, sender);
      await choose(tester);
      (container.read(appControllerProvider.notifier) as _App).retire();
      await tester.pumpAndSettle();
      expect(find.text('Fixture recipient'), findsNothing);
      expect(find.byType(ShareLinkSheet), findsNothing);
      expect(find.text('open'), findsOneWidget);
      expect(sender.calls, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
