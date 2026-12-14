import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/identity.dart';
import 'package:xveil/features/chat/unified_inbox_open.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/multi_identity_session.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/unified_inbox.dart';

NodeId _id(int s) => NodeId(Uint8List.fromList(List.filled(32, s)));

/// Models the identity the app is actually showing, including the ways a switch
/// can fail to produce the requested owner: a silent refusal (the real
/// `switchIdentity` returns void and no-ops on an unknown label) and landing on
/// a DIFFERENT identity than the one asked for.
class _App extends AppController {
  _App(this.activeLabel);

  String? activeLabel;
  int epoch = 0;
  bool held = true;
  bool refuseSwitch = false;
  String? landOn;
  void Function()? duringSwitch;
  final switches = <String>[];

  @override
  AppState build() => AppState(
    AppPhase.ready,
    identity: Identity(nodeId: _id(9), displayName: 'A'),
    activeIdentity: activeLabel,
  );

  @override
  IdentityLease leaseIdentity() => IdentityLease(activeLabel, epoch, 0);

  /// Mirrors the real predicate's contract for these cases: the lease must name
  /// the identity currently shown, in its current activation.
  @override
  bool holdsIdentity(IdentityLease lease) =>
      held && lease.label == activeLabel && lease.epoch == epoch;

  @override
  Future<void> switchIdentity(String label) async {
    switches.add(label);
    // The window: anything can happen to the session while this is in flight.
    await Future<void>.delayed(Duration.zero);
    duringSwitch?.call();
    if (refuseSwitch) return;
    activeLabel = landOn ?? label;
    epoch++;
  }
}

class _Store extends Fake implements Storage {
  _Store(this.known);
  final Set<String> known;
  int contactReads = 0;
  void Function()? duringRead;

  @override
  Future<Contact?> getContact(NodeId nodeId) async {
    contactReads++;
    await Future<void>.delayed(Duration.zero);
    duringRead?.call();
    return known.contains(nodeId.hex)
        ? Contact(nodeId: nodeId, name: 'p')
        : null;
  }
}

class _Messaging extends Fake implements MessagingService {}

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

UnifiedInboxEntry _entry(String label, int seed) => UnifiedInboxEntry(
  identityLabel: label,
  conversation: Conversation(
    peer: Contact(nodeId: _id(seed), name: 'p'),
  ),
);

/// Hosts a real router so a refusal is observed as "no navigation", not merely
/// as a returned false. The active store/pipeline follow the app's active label,
/// so a successful switch really installs the owner's own objects.
({Widget host, GoRouter router, List<bool> results}) _host({
  required _App app,
  required MultiIdentitySession session,
  required UnifiedInboxEntry entry,
}) {
  final results = <bool>[];
  late final GoRouter router;
  Storage activeStore() =>
      session.storageFor(app.activeLabel ?? '') ?? session.storageFor('home')!;
  MessagingService activeMessaging() =>
      session.messagingFor(app.activeLabel ?? '') ??
      session.messagingFor('home')!;
  final host = ProviderScope(
    overrides: [
      appControllerProvider.overrideWith(() => app),
      sessionProvider.overrideWith((_) => session),
      activeIdentityProvider.overrideWith((_) => app.activeLabel),
      storageProvider.overrideWith((_) => activeStore()),
      messagingServiceProvider.overrideWith((_) => activeMessaging()),
    ],
    child: Builder(
      builder: (context) => MaterialApp.router(
        localizationsDelegates: AppL10n.localizationsDelegates,
        supportedLocales: AppL10n.supportedLocales,
        routerConfig: router,
      ),
    ),
  );
  router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (context, state) => Consumer(
          builder: (context, ref, _) => Scaffold(
            body: TextButton(
              onPressed: () async {
                results.add(await openUnifiedInboxEntry(context, ref, entry));
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
      GoRoute(
        path: '/chat/:peer',
        builder: (context, state) =>
            Scaffold(body: Text('chat:${state.pathParameters['peer']}')),
      ),
    ],
  );
  return (host: host, router: router, results: results);
}

({MultiIdentitySession session, _Store home, _Store work}) _twoIdentities({
  Set<String>? homeKnows,
  Set<String>? workKnows,
}) {
  final home = _Store(homeKnows ?? {_id(1).hex});
  final work = _Store(workKnows ?? {_id(1).hex});
  final session = _Session(
    {'home': home, 'work': work},
    {'home': _Messaging(), 'work': _Messaging()},
  );
  return (session: session, home: home, work: work);
}

/// Navigation is observed by the destination's rendered content, the way the
/// other router tests in this suite do it.
bool _onChat(WidgetTester tester, int seed) =>
    find.text('chat:${_id(seed).hex}').evaluate().isNotEmpty;

void main() {
  testWidgets('a row of the active identity opens without a switch', (
    tester,
  ) async {
    final app = _App('home');
    final t = _twoIdentities();
    final h = _host(app: app, session: t.session, entry: _entry('home', 1));
    await tester.pumpWidget(h.host);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(h.results, [true]);
    expect(app.switches, isEmpty, reason: 'already the owner');
    expect(_onChat(tester, 1), isTrue);
  });

  testWidgets('a foreign row switches to its owner, then opens', (
    tester,
  ) async {
    final app = _App('home');
    final t = _twoIdentities();
    final h = _host(app: app, session: t.session, entry: _entry('work', 1));
    await tester.pumpWidget(h.host);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(app.switches, ['work']);
    expect(h.results, [true]);
    expect(_onChat(tester, 1), isTrue);
    // The peer was confirmed in the OWNER's store, not the previously active one.
    expect(t.work.contactReads, 1);
    expect(t.home.contactReads, 0);
  });

  testWidgets('a refused switch never opens the peer in the wrong identity', (
    tester,
  ) async {
    final app = _App('home')..refuseSwitch = true;
    final t = _twoIdentities();
    final h = _host(app: app, session: t.session, entry: _entry('work', 1));
    await tester.pumpWidget(h.host);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(app.switches, ['work']);
    expect(h.results, [false]);
    expect(_onChat(tester, 1), isFalse);
    // The same peer exists in home's store; opening it there is the misroute.
    expect(t.home.contactReads, 0);
  });

  testWidgets('landing on a third identity does not open the row', (
    tester,
  ) async {
    final app = _App('home')..landOn = 'other';
    final t = _twoIdentities();
    final h = _host(app: app, session: t.session, entry: _entry('work', 1));
    await tester.pumpWidget(h.host);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(h.results, [false]);
    expect(_onChat(tester, 1), isFalse);
    expect(t.home.contactReads, 0);
    expect(t.work.contactReads, 0);
  });

  testWidgets('a lock during the contact read aborts the open', (tester) async {
    final app = _App('work');
    final t = _twoIdentities();
    t.work.duringRead = () => app.held = false;
    final h = _host(app: app, session: t.session, entry: _entry('work', 1));
    await tester.pumpWidget(h.host);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(h.results, [false]);
    expect(_onChat(tester, 1), isFalse);
  });

  testWidgets('an identity that left the session is refused up front', (
    tester,
  ) async {
    final app = _App('home');
    final home = _Store({_id(1).hex});
    // 'work' has no store in this session at all.
    final session = _Session({'home': home}, {'home': _Messaging()});
    final h = _host(app: app, session: session, entry: _entry('work', 1));
    await tester.pumpWidget(h.host);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(h.results, [false]);
    expect(_onChat(tester, 1), isFalse);
    expect(
      app.switches,
      isEmpty,
      reason: 'refused without touching the active identity',
    );
    expect(home.contactReads, 0, reason: 'no fallback to another store');
  });

  testWidgets('a half-booted owner (no pipeline) is refused', (tester) async {
    final app = _App('home');
    final home = _Store({_id(1).hex});
    final work = _Store({_id(1).hex});
    final session = _Session(
      {'home': home, 'work': work},
      {'home': _Messaging()},
    );
    final h = _host(app: app, session: session, entry: _entry('work', 1));
    await tester.pumpWidget(h.host);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(h.results, [false]);
    expect(_onChat(tester, 1), isFalse);
    expect(app.switches, isEmpty);
  });

  testWidgets('a peer the owner does not know is never fabricated', (
    tester,
  ) async {
    final app = _App('work');
    // The peer exists for home but NOT for work, the row's claimed owner.
    final t = _twoIdentities(workKnows: {});
    final h = _host(app: app, session: t.session, entry: _entry('work', 1));
    await tester.pumpWidget(h.host);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(h.results, [false]);
    expect(_onChat(tester, 1), isFalse);
    expect(t.work.contactReads, 1);
  });
}
