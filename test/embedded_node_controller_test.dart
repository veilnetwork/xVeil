import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/node_controller.dart';

class _Node implements EmbeddedNode {
  _Node({this.stopsCleanly = true});

  final bool stopsCleanly;
  int stops = 0;

  @override
  bool stop({Duration budget = const Duration(seconds: 10)}) {
    stops++;
    return stopsCleanly;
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
