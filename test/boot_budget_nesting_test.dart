// Budget nesting between a node controller's own start budget and the
// session's per-identity boot budget.
//
// MEASURED: a controller whose node never becomes ready gives up after its
// 25s readiness budget, and the session's 45s outer wait is long enough for
// that diagnosis to arrive. So a plain "never ready" boot is NOT the source of
// the bare `TimeoutException after 0:00:45` seen on a phone — this test pins
// the nesting that makes the diagnosis survive, so a future budget change
// cannot silently swallow it again.
@Timeout(Duration(minutes: 5))
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/data/storage/multi_space_store.dart';
import 'package:xveil/domain/roster.dart';
import 'package:xveil/state/multi_identity_session.dart';

import 'support/fake_multi_space.dart';

class _NeverReadyNode implements EmbeddedNode {
  @override
  Future<bool> stopAsync({
    Duration budget = const Duration(seconds: 10),
  }) async => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Uint8List _keys(int seed) => Uint8List.fromList(List.filled(64, seed));

void main() {
  test('a never-ready node is diagnosed inside its 25s readiness budget', () async {
    final controller = EmbeddedNodeController(
      appSocketPath: 'unused',
      starter: _NeverReadyNode.new,
      readinessProbe: () async => false,
    );
    addTearDown(controller.dispose);

    final watch = Stopwatch()..start();
    await controller.start();
    watch.stop();

    // ignore: avoid_print
    print('MEASURED inner start budget: ${watch.elapsedMilliseconds}ms '
        'phase=${controller.current.phase} msg=${controller.current.message}');
    expect(controller.current.phase, NodePhase.error);
    // Measured 25002ms: the readiness budget alone, not summed with the
    // configuration budget (configuration succeeded immediately here).
    expect(watch.elapsed, greaterThanOrEqualTo(const Duration(seconds: 24)));
    expect(watch.elapsed, lessThan(const Duration(seconds: 45)));
  });

  test('the session outer budget leaves room for that diagnosis', () async {
    final controller = EmbeddedNodeController(
      appSocketPath: 'unused',
      starter: _NeverReadyNode.new,
      readinessProbe: () async => false,
    );
    addTearDown(controller.dispose);

    final session = MultiIdentitySession(
      SyncWrappedAsyncMultiSpaceBacking(FakeMultiSpaceBacking()),
      runtimeDirBase: '/run-budget-probe',
      listenPortBase: 9000,
      // Exactly what RealVeilStack.startDeniable does: await the controller,
      // then turn a non-connected phase into a diagnosis.
      boot: (spec, storage) async {
        await controller.start();
        throw StateError('deniable node did not connect: never ready');
      },
    );
    addTearDown(session.disposeAll);

    final watch = Stopwatch()..start();
    await session.bootAll([
      RosterEntry(label: 'alice', spaceKeys: _keys(1)),
    ]);
    watch.stop();

    final failure = session.bootFailureFor('alice');
    // ignore: avoid_print
    print('MEASURED outer boot outcome: ${watch.elapsedMilliseconds}ms '
        'failure=$failure');
    expect(watch.elapsed, greaterThanOrEqualTo(const Duration(seconds: 24)));
    expect(watch.elapsed, lessThan(const Duration(seconds: 45)));
    // Measured 25026ms: the reason survives, instead of a bare timeout.
    expect(failure, isA<StateError>());
    expect(failure.toString(), contains('never ready'));
  });
}
