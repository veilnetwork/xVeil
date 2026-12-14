import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/features/chat/chats_screen.dart';
import 'package:xveil/features/identity/profile_avatar.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/group_service_providers.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/multi_identity_session.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/screen_lock_controller.dart';

NodeId _id(int s) => NodeId(Uint8List.fromList(List.filled(32, s)));

Conversation _conv(
  int seed,
  String name, {
  String? last,
  DateTime? at,
  int unread = 0,
}) => Conversation(
  unread: unread,
  peer: Contact(nodeId: _id(seed), name: name, status: ContactStatus.accepted),
  lastMessage: last == null
      ? null
      : Message(
          id: 'm$seed',
          conversationId: _id(seed).hex,
          direction: MessageDirection.incoming,
          body: last,
          timestamp: at ?? DateTime(2026, 1, 1),
        ),
);

class _Store extends Fake implements Storage {
  _Store(this.conversations);
  final List<Conversation> conversations;

  @override
  Future<List<Conversation>> loadConversations() async => conversations;

  @override
  Future<Contact?> getContact(NodeId nodeId) async => null;
}

class _Messaging extends Fake implements MessagingService {
  _Messaging(this.selfHex);
  final String selfHex;
  final _changes = StreamController<void>.broadcast();

  @override
  Stream<void> get changes => _changes.stream;

  @override
  bool get canBeReachedFirst => true;

  @override
  Stream<ContactStatusChange> get contactStatusChanges =>
      const Stream<ContactStatusChange>.empty();

  @override
  Future<String> savedSelfHex() async => selfHex;

  @override
  Future<DateTime?> disappearingCutoffOf(NodeId peer) async => null;

  Future<void> close() => _changes.close();
}

class _Session extends Fake implements MultiIdentitySession {
  _Session(this.stores, this.services);
  final Map<String, Storage> stores;
  final Map<String, MessagingService> services;

  @override
  List<String> get labels => stores.keys.toList();

  @override
  Storage? storageFor(String label) => stores[label];

  @override
  MessagingService? messagingFor(String label) => services[label];
}

class _Lock extends ScreenLockController {
  @override
  ScreenLockState build() => const ScreenLockState();
  void cover() => state = state.copyWith(locked: true);
}

Widget _host({
  _Lock? lock,
  required Map<String, List<Conversation>> byIdentity,
  String active = 'home',
}) {
  final stores = <String, Storage>{
    for (final e in byIdentity.entries) e.key: _Store(e.value),
  };
  final services = <String, MessagingService>{
    for (final label in byIdentity.keys) label: _Messaging(_id(200).hex),
  };
  final session = _Session(stores, services);
  return ProviderScope(
    overrides: [
      screenLockProvider.overrideWith(() => lock ?? _Lock()),
      sessionWorkIdentityProvider.overrideWithValue(_id(200)),
      sessionProvider.overrideWith((_) => session),
      activeIdentityProvider.overrideWith((_) => active),
      conversationsProvider.overrideWith(
        (_) => Stream.value(byIdentity[active]!),
      ),
      groupListProvider.overrideWith((_) => Stream.value(const [])),
      spaceListProvider.overrideWith((_) => Stream.value(const [])),
      nodeStatusProvider.overrideWith(
        (_) => Stream.value(
          const NodeStatus(phase: NodePhase.starting, peerCount: 4),
        ),
      ),
      sessionCountProvider.overrideWith((_) => Stream.value(4)),
    ],
    child: MaterialApp(
      localizationsDelegates: AppL10n.localizationsDelegates,
      supportedLocales: AppL10n.supportedLocales,
      home: const ChatsScreen(),
    ),
  );
}

Finder _filter(String? value) => find.byKey(ValueKey(('inbox-filter', value)));

/// The merge emits progressively; settle until every identity has landed.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  testWidgets(
    'only the active owner can request an avatar, even for the same peer',
    (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final lock = _Lock();
      await tester.pumpWidget(
        _host(
          lock: lock,
          byIdentity: {
            'home': [_conv(1, 'Local')],
            'all': [_conv(1, 'Foreign')],
            'Long identity ' * 4: [_conv(2, 'Long contact ' * 5)],
          },
        ),
      );
      await _settle(tester);
      expect(_filter(null), findsOneWidget);
      expect(_filter('all'), findsOneWidget);
      expect(
        find.descendant(
          of: find.widgetWithText(ListTile, 'Foreign'),
          matching: find.byType(IdentityAvatar),
        ),
        findsNothing,
      );
      expect(find.widgetWithText(ListTile, 'Foreign'), findsOneWidget);
      expect(
        find.descendant(
          of: find.widgetWithText(ListTile, 'Local'),
          matching: find.byType(IdentityAvatar),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      lock.cover();
      await tester.pump();
      expect(find.text('Foreign'), findsNothing);
      expect(_filter(null), findsNothing);
    },
  );

  testWidgets('several identities render one list with owner labels', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        byIdentity: {
          'home': [
            _conv(1, 'Alice', last: 'home hi', at: DateTime(2026, 1, 1)),
          ],
          'work': [_conv(2, 'Bob', last: 'work hi', at: DateTime(2026, 5, 1))],
        },
      ),
    );
    await _settle(tester);

    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Bob'), findsOneWidget);
    // Each row says which identity owns it.
    expect(find.text('home'), findsWidgets);
    expect(find.text('work'), findsWidgets);
    expect(_filter(null), findsOneWidget);

    // One recency-ordered list: Bob (May) above Alice (January).
    expect(
      tester.getTopLeft(find.text('Bob')).dy,
      lessThan(tester.getTopLeft(find.text('Alice')).dy),
    );
  });

  testWidgets('the filter narrows the list to one identity', (tester) async {
    await tester.pumpWidget(
      _host(
        byIdentity: {
          'home': [_conv(1, 'Alice', last: 'home hi')],
          'work': [_conv(2, 'Bob', last: 'work hi')],
        },
      ),
    );
    await _settle(tester);
    expect(find.text('Alice'), findsOneWidget);

    await tester.tap(_filter('work'));
    await _settle(tester);

    expect(find.text('Bob'), findsOneWidget);
    expect(find.text('Alice'), findsNothing);

    await tester.tap(_filter(null));
    await _settle(tester);
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Bob'), findsOneWidget);
  });

  testWidgets('unread is visible per identity without selecting it', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        byIdentity: {
          'home': [_conv(1, 'Alice', last: 'a', unread: 2)],
          'work': [_conv(2, 'Bob', last: 'b', unread: 3)],
        },
      ),
    );
    await _settle(tester);

    // All = 5, work = 3: a buried identity's waiting messages are visible.
    expect(find.text('All · 5'), findsOneWidget);
    expect(find.text('work · 3'), findsOneWidget);
    expect(find.text('home · 2'), findsOneWidget);
  });

  testWidgets('one identity keeps the existing single-user screen', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        byIdentity: {
          'home': [_conv(1, 'Alice', last: 'hey')],
        },
      ),
    );
    await _settle(tester);

    expect(find.text('Alice'), findsOneWidget);
    // No inbox chrome and no owner tag when there is only one identity.
    expect(_filter(null), findsNothing);
    expect(find.text('home'), findsNothing);
  });
}
