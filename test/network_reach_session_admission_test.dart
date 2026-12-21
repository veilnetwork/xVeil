import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/data/transport/loopback_transport.dart';
import 'package:xveil/state/messaging_core.dart';
import 'support/fake_hv_container.dart';
import 'package:xveil/domain/identity.dart';
import 'package:xveil/features/home/network_reach_banner.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/messaging_providers.dart';
import 'package:xveil/state/providers.dart';

class _Application extends AppController {
  _Application(this.phase);
  final AppPhase phase;
  @override
  AppState build() => AppState(
    phase,
    identity: Identity(nodeId: NodeId(Uint8List(32)..fillRange(0, 32, 1))),
  );
}

class _Node extends Fake implements NodeController {
  final changes = StreamController<NodeStatus>.broadcast(sync: true);

  @override
  var current = const NodeStatus(phase: NodePhase.starting);

  @override
  Stream<NodeStatus> status() => changes.stream;

  void connect() {
    current = const NodeStatus(phase: NodePhase.connected);
    changes.add(current);
  }
}

class _Registration extends Fake implements MessagingService {
  @override
  bool canBeReachedFirst = false;
}

void main() {
  testWidgets('a quiet zero count still reports an unreachable Veil network', (
    tester,
  ) async {
    final counts = StreamController<int>();
    addTearDown(counts.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appControllerProvider.overrideWith(() => _Application(AppPhase.ready)),
          messagingServiceProvider.overrideWithValue(
            _Registration()..canBeReachedFirst = true,
          ),
          bundledSeedsChoiceProvider.overrideWith((_) => true),
          sessionCountProvider.overrideWith((_) => counts.stream),
          nodeStatusProvider.overrideWith(
            (_) => Stream.value(const NodeStatus(phase: NodePhase.connected)),
          ),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: Scaffold(body: NetworkReachBanner()),
        ),
      ),
    );
    counts.add(0);
    await tester.pumpAndSettle();
    final warning = find.byIcon(Icons.wifi_tethering_off);
    expect(warning, findsNothing);
    await tester.pump(kNetworkFirstPeerGrace);
    expect(warning, findsNothing);
    await tester.pump(kNetworkReachSettle);
    expect(warning, findsOneWidget);
    counts.add(1);
    await tester.pumpAndSettle();
    expect(warning, findsNothing);
    counts.add(0);
    await tester.pumpAndSettle();
    await tester.pump(kNetworkReachSettle);
    expect(warning, findsOneWidget);
  });

  testWidgets('registration clears the warning even with a stable peer count', (
    tester,
  ) async {
    final service = _Registration();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appControllerProvider.overrideWith(
            () => _Application(AppPhase.ready),
          ),
          messagingServiceProvider.overrideWithValue(service),
          sessionCountProvider.overrideWith((_) => Stream.value(6)),
          nodeStatusProvider.overrideWith(
            (_) => Stream.value(const NodeStatus(phase: NodePhase.connected)),
          ),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppL10n.localizationsDelegates,
          supportedLocales: AppL10n.supportedLocales,
          home: Scaffold(body: NetworkReachBanner()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(kNetworkUnreachableSettle);
    expect(find.byIcon(Icons.markunread_mailbox_outlined), findsOneWidget);
    service.canBeReachedFirst = true;
    await tester.pump(const Duration(seconds: 6));
    expect(find.byIcon(Icons.markunread_mailbox_outlined), findsNothing);
  });

  test(
    'node status keeps a transition during the first notification',
    () async {
      final node = _Node();
      final container = ProviderContainer(
        overrides: [nodeControllerProvider.overrideWithValue(node)],
      );
      addTearDown(node.changes.close);
      addTearDown(container.dispose);
      final observed = <NodePhase>[];
      container.listen(nodeStatusProvider, (_, next) {
        final phase = next.asData?.value.phase;
        if (phase == null) return;
        observed.add(phase);
        if (phase == NodePhase.starting) node.connect();
      });
      await pumpEventQueue();
      expect(observed, [NodePhase.starting, NodePhase.connected]);
    },
  );

  testWidgets(
    'network banner can remount after its cached controller changes',
    (tester) async {
      final storage = FakeHvContainer().storage();
      await storage.open(password: 'fixture', createIfMissing: true);
      final messaging = MessagingService(LoopbackTransport(), storage);
      final show = ValueNotifier(true);
      final container = ProviderContainer(
        overrides: [
          appControllerProvider.overrideWith(
            () => _Application(AppPhase.ready),
          ),
          singleSpaceStorageProvider.overrideWithValue(storage),
          messagingServiceProvider.overrideWithValue(messaging),
        ],
      );
      container.read(nodeBootStateProvider.notifier).state = const NodeStatus(
        phase: NodePhase.connected,
      );
      try {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: ValueListenableBuilder<bool>(
                valueListenable: show,
                builder: (_, visible, _) =>
                    visible ? const NetworkReachBanner() : const SizedBox(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          container.read(nodeStatusProvider).asData?.value.phase,
          NodePhase.connected,
        );
        show.value = false;
        await tester.pumpAndSettle();
        // The normal home route is absent while maintenance replaces the node.
        // Its always-alive stream retains a cached controller dependency.
        container.read(nodeBootStateProvider.notifier).state = const NodeStatus(
          phase: NodePhase.error,
        );
        await tester.pumpAndSettle();
        show.value = true;
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          container.read(nodeStatusProvider).asData?.value.phase,
          NodePhase.error,
        );
      } finally {
        await tester.pumpWidget(const SizedBox());
        container.dispose();
        show.dispose();
        await messaging.dispose();
        await storage.close();
      }
    },
  );

  for (final ending in [false, true]) {
    testWidgets(
      'network banner avoids session services when ${ending ? 'ending' : 'locked'}',
      (tester) async {
        var reads = 0;
        final container = ProviderContainer(
          overrides: [
            appControllerProvider.overrideWith(
              () => _Application(ending ? AppPhase.ready : AppPhase.locked),
            ),
            nodeStatusProvider.overrideWith((ref) {
              reads++;
              throw StateError('network banner read a sealed session');
            }),
            messagingServiceProvider.overrideWith((ref) {
              reads++;
              throw StateError('network banner read a sealed session');
            }),
          ],
        );
        if (ending) container.read(sessionEndDepthProvider.notifier).state = 1;
        try {
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: NetworkReachBanner()),
            ),
          );
          expect(tester.takeException(), isNull);
          expect(reads, 0);
        } finally {
          await tester.pumpWidget(const SizedBox());
          container.dispose();
        }
      },
    );
  }
}
