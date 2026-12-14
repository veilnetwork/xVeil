// Opening a unified-inbox row is a claim about ONE activation of ONE session.
//
// The row says "identity L owns this peer". Routing is `/chat/<hex>`, which
// renders whatever the ACTIVE identity knows about that hex — so every step
// between the tap and the route has to prove that the identity, the session and
// the services behind them are still the ones the claim was made under.
//
// The regressions these tests pin:
//
//  * Re-leasing AFTER the contact read accepted the same label on a NEW
//    activation. A -> B -> A, or a lock/unlock of another container, leaves the
//    label equal while every service was rebuilt; the read was made under the
//    previous claim and cannot be confirmed by a fresh one.
//  * Falling back to the single-identity store when no master session is
//    installed. That store belongs to a different container entirely.
//  * A session REPLACED while the read was in flight, with the same labels.
//  * A refused switch or a thrown read escaping into the tap handler.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/multi_space_store.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/features/chat/unified_inbox_open.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/messaging_core.dart';
import 'package:xveil/state/messaging_providers.dart';
import 'package:xveil/state/multi_identity_session.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/unified_inbox.dart';

import 'support/fake_multi_space.dart';

/// A label that would corrupt a URL if it were ever interpolated into one.
const ownerLabel = 'team/a?b#c';
const otherLabel = 'other';

class _Pipe implements MessagingService {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('messaging: ${invocation.memberName}');
}

/// The owner's store. [gate] holds the read open so a test can move the world
/// while the contact read is in flight — the window the guards exist for.
class _Store implements Storage {
  _Store({this.contact});

  Contact? contact;
  Completer<void>? gate;
  Object? error;
  final reads = <NodeId>[];

  @override
  Future<Contact?> getContact(NodeId nodeId) async {
    reads.add(nodeId);
    final held = gate;
    if (held != null) await held.future;
    final thrown = error;
    if (thrown != null) throw thrown;
    return contact;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('store: ${invocation.memberName}');
}

class _Session extends MultiIdentitySession {
  _Session({Map<String, Storage>? stores, Map<String, MessagingService>? pipes})
    : stores = stores ?? {},
      pipes = pipes ?? {},
      super(
        SyncWrappedAsyncMultiSpaceBacking(FakeMultiSpaceBacking()),
        runtimeDirBase: '/private/tmp/xveil-unified-inbox-guard',
        listenPortBase: 0,
      );

  final Map<String, Storage> stores;
  final Map<String, MessagingService> pipes;

  /// When set, every resolution hands back a NEW store: the label survives,
  /// the object behind it does not.
  bool unstableStores = false;

  @override
  Storage? storageFor(String label) {
    final store = stores[label];
    if (store == null) return null;
    return unstableStores ? _Store(contact: (store as _Store).contact) : store;
  }

  @override
  MessagingService? messagingFor(String label) => pipes[label];
}

class _App extends AppController {
  _App() : active = otherLabel, phase = AppPhase.ready;

  String? active;
  AppPhase phase;
  int epoch = 0;
  int lifecycle = 0;
  bool holds = true;
  ProviderContainer? container;
  final switches = <String>[];
  Object? switchError;
  void Function(String)? afterSwitch;

  @override
  AppState build() =>
      AppState(phase, identities: const [ownerLabel, otherLabel]);

  @override
  IdentityLease leaseIdentity() => IdentityLease(active, epoch, lifecycle);

  @override
  bool holdsIdentity(IdentityLease lease) => holds && lease == leaseIdentity();

  @override
  Future<void> switchIdentity(String label) async {
    switches.add(label);
    final thrown = switchError;
    if (thrown != null) throw thrown;
    active = label;
    container?.read(activeIdentityProvider.notifier).state = label;
    afterSwitch?.call(label);
  }

  /// A new activation of the SAME label: A -> B -> A, or another container
  /// unlocked behind the same name. A fresh lease matches it; the old one must
  /// not.
  void reactivateSameLabel() => epoch++;

  void goPhase(AppPhase next) {
    phase = next;
    state = AppState(next, identities: const [ownerLabel, otherLabel]);
  }
}

class _Probe extends ConsumerWidget {
  const _Probe({required this.entry, required this.results});

  final UnifiedInboxEntry entry;
  final List<bool> results;

  @override
  Widget build(BuildContext context, WidgetRef ref) => TextButton(
    onPressed: () async {
      results.add(await openUnifiedInboxEntry(context, ref, entry));
    },
    child: const Text('open'),
  );
}

void main() {
  final peerId = NodeId.fromHex('a' * 64);
  final entry = UnifiedInboxEntry(
    identityLabel: ownerLabel,
    conversation: Conversation(peer: Contact(nodeId: peerId)),
  );

  late _App app;
  late _Session session;
  late _Store ownerStore;
  late _Store otherStore;
  late _Pipe ownerPipe;
  late ProviderContainer container;
  late GoRouter router;
  late List<bool> results;
  late List<String> chatLocations;

  setUp(() {
    ownerStore = _Store(
      contact: Contact(nodeId: peerId, name: 'peer'),
    );
    otherStore = _Store(
      contact: Contact(nodeId: peerId, name: 'wrong'),
    );
    ownerPipe = _Pipe();
    session = _Session(
      stores: {ownerLabel: ownerStore, otherLabel: otherStore},
      pipes: {ownerLabel: ownerPipe, otherLabel: _Pipe()},
    );
    app = _App();
    results = [];
    chatLocations = [];
    container = ProviderContainer(
      overrides: [
        appControllerProvider.overrideWith(() => app),
        singleSpaceStorageProvider.overrideWithValue(_Store()),
      ],
    );
    app.container = container;
    addTearDown(container.dispose);
    router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => _Probe(entry: entry, results: results),
        ),
        GoRoute(path: '/blank', builder: (_, _) => const SizedBox.shrink()),
        GoRoute(
          path: '/chat/:peer',
          builder: (context, state) {
            chatLocations.add(state.uri.toString());
            return const SizedBox.shrink();
          },
        ),
      ],
    );
    addTearDown(router.dispose);
  });

  Future<void> mount(
    WidgetTester tester, {
    _Session? installed,
    String? active = otherLabel,
  }) async {
    container.read(sessionProvider.notifier).state = installed ?? session;
    container.read(activeIdentityProvider.notifier).state = active;
    // Build the controller now: the screen only reads it on tap, and a test
    // that moves the phase before the tap needs a live notifier to move.
    container.read(appControllerProvider);
    app.active = active;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester) async {
    await tester.tap(find.text('open'));
    await tester.pump();
  }

  testWidgets('opens the owner store route with the peer hex and no label', (
    tester,
  ) async {
    await mount(tester);
    await tap(tester);
    await tester.pumpAndSettle();

    expect(results, [true]);
    expect(app.switches, [ownerLabel]);
    expect(ownerStore.reads, [peerId]);
    expect(otherStore.reads, isEmpty);
    expect(chatLocations, ['/chat/${'a' * 64}']);
    // The label must not reach navigation history.
    expect(chatLocations.single, isNot(contains('team')));
  });

  testWidgets('no master session: refuses instead of using the single store', (
    tester,
  ) async {
    container.read(sessionProvider.notifier).state = null;
    container.read(activeIdentityProvider.notifier).state = null;
    app.active = null;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();

    await tap(tester);
    await tester.pumpAndSettle();

    expect(results, [false]);
    expect(app.switches, isEmpty);
    expect(ownerStore.reads, isEmpty);
    expect(chatLocations, isEmpty);
  });

  testWidgets('not ready: refuses before switching or reading', (tester) async {
    await mount(tester);
    app.goPhase(AppPhase.locked);

    await tap(tester);
    await tester.pumpAndSettle();

    expect(results, [false]);
    expect(app.switches, isEmpty);
    expect(ownerStore.reads, isEmpty);
    expect(chatLocations, isEmpty);
  });

  testWidgets('owner has no store in this session: no switch, no read', (
    tester,
  ) async {
    session.stores.remove(ownerLabel);
    await mount(tester);

    await tap(tester);
    await tester.pumpAndSettle();

    expect(results, [false]);
    expect(app.switches, isEmpty);
    expect(ownerStore.reads, isEmpty);
    expect(chatLocations, isEmpty);
  });

  testWidgets('owner has storage but no pipeline: refuses before switching', (
    tester,
  ) async {
    session.pipes.remove(ownerLabel);
    await mount(tester);

    await tap(tester);
    await tester.pumpAndSettle();

    expect(results, [false]);
    expect(app.switches, isEmpty);
    expect(ownerStore.reads, isEmpty);
    expect(chatLocations, isEmpty);
  });

  testWidgets('switch installs a REPLACEMENT session: refuses, no read', (
    tester,
  ) async {
    final replacement = _Session(
      stores: {ownerLabel: ownerStore, otherLabel: otherStore},
      pipes: {ownerLabel: ownerPipe, otherLabel: _Pipe()},
    );
    app.afterSwitch = (_) {
      container.read(sessionProvider.notifier).state = replacement;
    };
    await mount(tester);

    await tap(tester);
    await tester.pumpAndSettle();

    expect(results, [false]);
    expect(ownerStore.reads, isEmpty);
    expect(chatLocations, isEmpty);
  });

  testWidgets('a thrown switch fails closed', (tester) async {
    app.switchError = StateError('selection refused');
    await mount(tester);

    await tap(tester);
    await tester.pumpAndSettle();

    expect(results, [false]);
    expect(ownerStore.reads, isEmpty);
    expect(chatLocations, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('switch lands locked: refuses before the read', (tester) async {
    app.afterSwitch = (_) => app.goPhase(AppPhase.locked);
    await mount(tester);

    await tap(tester);
    await tester.pumpAndSettle();

    expect(results, [false]);
    expect(ownerStore.reads, isEmpty);
    expect(chatLocations, isEmpty);
  });

  testWidgets('post-switch lease not held: refuses before the read', (
    tester,
  ) async {
    app.afterSwitch = (_) => app.holds = false;
    await mount(tester);

    await tap(tester);
    await tester.pumpAndSettle();

    expect(results, [false]);
    expect(ownerStore.reads, isEmpty);
    expect(chatLocations, isEmpty);
  });

  testWidgets('switch silently leaves another identity active: refuses', (
    tester,
  ) async {
    // switchIdentity swallows failure: it returns having activated nothing.
    app.afterSwitch = (_) {
      app.active = otherLabel;
      container.read(activeIdentityProvider.notifier).state = otherLabel;
    };
    await mount(tester);

    await tap(tester);
    await tester.pumpAndSettle();

    expect(results, [false]);
    expect(ownerStore.reads, isEmpty);
    expect(chatLocations, isEmpty);
  });

  testWidgets('same label over a REBUILT store: refuses before the read', (
    tester,
  ) async {
    session.unstableStores = true;
    await mount(tester);

    await tap(tester);
    await tester.pumpAndSettle();

    expect(results, [false]);
    expect(chatLocations, isEmpty);
  });

  testWidgets(
    'same label re-activated DURING the read does not confirm it (A -> B -> A)',
    (tester) async {
      ownerStore.gate = Completer<void>();
      await mount(tester);
      await tap(tester);
      expect(ownerStore.reads, [peerId]);

      // Away and back: the label matches again, the activation does not. A
      // fresh lease taken here would wrongly confirm the earlier read.
      app.reactivateSameLabel();
      ownerStore.gate!.complete();
      await tester.pumpAndSettle();

      expect(app.leaseIdentity().label, ownerLabel);
      expect(results, [false]);
      expect(chatLocations, isEmpty);
    },
  );

  testWidgets('session replaced DURING the read: refuses', (tester) async {
    ownerStore.gate = Completer<void>();
    await mount(tester);
    await tap(tester);

    // Same labels, same lease — a different session object.
    container.read(sessionProvider.notifier).state = _Session(
      stores: {ownerLabel: ownerStore, otherLabel: otherStore},
      pipes: {ownerLabel: ownerPipe, otherLabel: _Pipe()},
    );
    ownerStore.gate!.complete();
    await tester.pumpAndSettle();

    expect(results, [false]);
    expect(chatLocations, isEmpty);
  });

  testWidgets('lock DURING the read: refuses', (tester) async {
    ownerStore.gate = Completer<void>();
    await mount(tester);
    await tap(tester);

    app.goPhase(AppPhase.locked);
    ownerStore.gate!.complete();
    await tester.pumpAndSettle();

    expect(results, [false]);
    expect(chatLocations, isEmpty);
  });

  testWidgets('active identity moves DURING the read: refuses', (tester) async {
    ownerStore.gate = Completer<void>();
    await mount(tester);
    await tap(tester);

    app.active = otherLabel;
    container.read(activeIdentityProvider.notifier).state = otherLabel;
    ownerStore.gate!.complete();
    await tester.pumpAndSettle();

    expect(results, [false]);
    expect(chatLocations, isEmpty);
  });

  testWidgets('owner pipeline replaced DURING the read: refuses', (
    tester,
  ) async {
    ownerStore.gate = Completer<void>();
    await mount(tester);
    await tap(tester);

    // The session hands out a rebuilt pipeline and the UI re-resolves it: the
    // label is unchanged, the object behind it is not.
    session.pipes[ownerLabel] = _Pipe();
    container.invalidate(messagingServiceProvider);
    ownerStore.gate!.complete();
    await tester.pumpAndSettle();

    expect(results, [false]);
    expect(chatLocations, isEmpty);
  });

  testWidgets('owner does not know the peer: no route', (tester) async {
    ownerStore.contact = null;
    await mount(tester);

    await tap(tester);
    await tester.pumpAndSettle();

    expect(results, [false]);
    expect(ownerStore.reads, [peerId]);
    expect(chatLocations, isEmpty);
  });

  testWidgets('a thrown contact read fails closed', (tester) async {
    ownerStore.error = StateError('store closed');
    await mount(tester);

    await tap(tester);
    await tester.pumpAndSettle();

    expect(results, [false]);
    expect(chatLocations, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('unmounted DURING the read: no route', (tester) async {
    ownerStore.gate = Completer<void>();
    await mount(tester);
    await tap(tester);

    router.go('/blank');
    await tester.pumpAndSettle();
    ownerStore.gate!.complete();
    await tester.pumpAndSettle();

    expect(results, [false]);
    expect(chatLocations, isEmpty);
  });
}
