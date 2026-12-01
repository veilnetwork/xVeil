import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/node_controller.dart';

class _Node implements EmbeddedNode {
  _Node({this.stopsCleanly = true, this.stopResult});

  final bool stopsCleanly;
  final Future<bool>? stopResult;
  int stops = 0;

  @override
  Future<bool> stopAsync({
    Duration budget = const Duration(seconds: 10),
  }) async {
    stops++;
    return stopResult ?? stopsCleanly;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('a stop during the first probe supersedes the pending start', () async {
    final probe = Completer<bool>();
    var started = false;
    final controller = EmbeddedNodeController(
      appSocketPath: 'unused',
      readinessProbe: () => probe.future,
      starter: () {
        started = true;
        return _Node();
      },
      readinessTimeout: const Duration(milliseconds: 50),
    );
    addTearDown(controller.dispose);

    final starting = controller.start();
    await controller.stop();
    probe.complete(false);
    await starting;

    expect(started, isFalse);
    expect(controller.current.phase, NodePhase.stopped);
  });

  test('stop owns the node while configuration is pending', () async {
    final configuring = Completer<void>();
    final firstConfig = Completer<void>();
    final nodes = [_Node(), _Node()];
    var starts = 0;
    var probes = 0;
    final controller = EmbeddedNodeController(
      appSocketPath: 'unused',
      starter: () => nodes[starts++],
      configure: (node) async {
        if (identical(node, nodes.first)) {
          configuring.complete();
          await firstConfig.future;
        }
      },
      readinessProbe: () async => ++probes == 3,
    );
    addTearDown(controller.dispose);

    final oldStart = controller.start();
    await configuring.future;
    expect(controller.current.phase, NodePhase.starting);
    expect(probes, 1);

    await controller.stop();
    expect(nodes.first.stops, 1);
    expect(controller.current.phase, NodePhase.stopped);
    final replacement = controller.start();
    await Future<void>.delayed(Duration.zero);
    expect(starts, 1);
    expect(probes, 1);

    firstConfig.completeError(
      StateError('retired node rejected configuration'),
    );
    await oldStart;
    await replacement;
    expect(starts, 2);
    expect(probes, 3);
    expect(nodes.map((node) => node.stops), [1, 0]);
    expect(controller.current.phase, NodePhase.connected);
  });

  test('configuration failure leaves the node available for cleanup', () async {
    final node = _Node();
    var probes = 0;
    final controller = EmbeddedNodeController(
      appSocketPath: 'unused',
      starter: () => node,
      configure: (_) async => throw StateError('configuration rejected'),
      readinessProbe: () async => ++probes > 1,
    );
    addTearDown(controller.dispose);

    await controller.start();
    expect(controller.current.phase, NodePhase.error);
    expect(controller.current.message, contains('configuration rejected'));
    expect(probes, 1);

    await controller.stop();
    expect(node.stops, 1);
    expect(controller.current.phase, NodePhase.stopped);
  });

  test(
    'configuration timeout retains the request until it really settles',
    () async {
      final oldConfiguration = Completer<void>();
      final nodes = [_Node(), _Node()];
      var started = 0;
      var probes = 0;
      final controller = EmbeddedNodeController(
        appSocketPath: 'unused',
        starter: () => nodes[started++],
        configure: (node) async {
          if (identical(node, nodes.first)) await oldConfiguration.future;
        },
        configurationTimeout: const Duration(milliseconds: 50),
        readinessProbe: () async => ++probes == 3,
      );
      addTearDown(controller.dispose);

      await controller.start().timeout(const Duration(seconds: 3));
      expect(controller.current.phase, NodePhase.error);
      expect(
        controller.current.message,
        contains('configuration did not finish'),
      );
      expect(controller.pendingConfiguration, isNotNull);
      expect(probes, 1, reason: 'readiness must wait for configuration');

      final replacing = controller.start();
      await Future<void>.delayed(Duration.zero);
      expect(nodes.first.stops, 1);
      expect(started, 1);
      expect(probes, 1, reason: 'old request can still reach the admin socket');

      oldConfiguration.completeError(StateError('late native rejection'));
      await replacing;
      expect(controller.pendingConfiguration, isNull);
      expect(started, 2);
      expect(controller.current.phase, NodePhase.connected);
    },
  );

  test('concurrent stops wait for the same native exit', () async {
    final exit = Completer<bool>();
    final node = _Node(stopResult: exit.future);
    var started = false;
    final controller = EmbeddedNodeController(
      appSocketPath: 'unused',
      starter: () {
        started = true;
        return node;
      },
      readinessProbe: () async => started,
    );
    addTearDown(controller.dispose);
    await controller.start();

    var completed = 0;
    final firstStop = controller.stop().then((_) => completed++);
    final secondStop = controller.stop().then((_) => completed++);
    await Future<void>.delayed(Duration.zero);
    final completedBeforeExit = completed;
    final phaseBeforeExit = controller.current.phase;
    exit.complete(true);
    await Future.wait([firstStop, secondStop]);

    expect(completedBeforeExit, 0);
    expect(phaseBeforeExit, NodePhase.connected);
    expect(node.stops, 1);
    expect(controller.current.phase, NodePhase.stopped);
  });

  test('stop supersedes a retry waiting for a failed node to exit', () async {
    final exit = Completer<bool>();
    final node = _Node(stopResult: exit.future);
    var starts = 0;
    final controller = EmbeddedNodeController(
      appSocketPath: 'unused',
      starter: () {
        starts++;
        return node;
      },
      configure: (_) async => throw StateError('configuration rejected'),
      readinessProbe: () async => false,
    );
    addTearDown(controller.dispose);
    await controller.start();
    expect(controller.current.phase, NodePhase.error);

    final retry = controller.start();
    final stopping = controller.stop();
    exit.complete(true);
    await Future.wait([retry, stopping]);

    expect(starts, 1);
    expect(node.stops, 1);
    expect(controller.current.phase, NodePhase.stopped);
  });

  test('a late readiness result does not override a newer start', () async {
    final polling = Completer<void>();
    final late = Completer<bool>();
    final nodes = [_Node(), _Node()];
    var probes = 0;
    var starts = 0;
    final controller = EmbeddedNodeController(
      appSocketPath: 'unused',
      readinessProbe: () {
        switch (++probes) {
          case 2:
            polling.complete();
            return late.future;
          case 4:
            // The replacement never reaches readiness.
            throw StateError('replacement probe failed');
          default:
            return Future.value(false);
        }
      },
      starter: () => nodes[starts++],
    );
    addTearDown(controller.dispose);

    final starting = controller.start();
    await polling.future;
    await controller.stop();
    await controller.start();
    late.complete(true);
    await starting;

    expect(starts, 2);
    expect(nodes.map((node) => node.stops), [1, 0]);
    expect(controller.current.phase, NodePhase.error);
    expect(controller.current.message, contains('replacement probe failed'));
  });

  test(
    'an unresponsive probe times out and retry retires the first node',
    () async {
      final nodes = [_Node(), _Node()];
      final pending = Completer<bool>();
      var probes = 0;
      var starts = 0;
      final controller = EmbeddedNodeController(
        appSocketPath: 'unused',
        readinessProbe: () {
          switch (++probes) {
            case 2:
              return pending.future;
            case 4:
              return Future.value(true);
            default:
              return Future.value(false);
          }
        },
        starter: () {
          if (starts == 1) expect(nodes.first.stops, 1);
          return nodes[starts++];
        },
        readinessTimeout: const Duration(milliseconds: 50),
      );
      addTearDown(controller.dispose);

      await controller.start();
      expect(controller.current.phase, NodePhase.error);
      expect(controller.current.message, contains('timeout'));
      expect(nodes.first.stops, 0);
      await controller.start();
      pending.complete(false);
      await Future<void>.delayed(Duration.zero);
      expect(controller.current.phase, NodePhase.connected);
      expect(starts, 2);
      expect(nodes.map((node) => node.stops), [1, 0]);
    },
  );

  test(
    'unconfirmed shutdown prevents a second start of the controller',
    () async {
      final node = _Node(stopsCleanly: false);
      var probes = 0;
      var starts = 0;
      final controller = EmbeddedNodeController(
        appSocketPath: 'unused',
        readinessProbe: () async => ++probes > 1,
        starter: () {
          starts++;
          return node;
        },
      );
      addTearDown(controller.dispose);

      await controller.start();
      expect(controller.current.phase, NodePhase.connected);
      await controller.stop();
      await controller.start();

      expect(controller.lastStopWasAbandoned, isTrue);
      expect(controller.current.phase, NodePhase.error);
      expect(starts, 1);
      expect(node.stops, 1);
    },
  );
}
