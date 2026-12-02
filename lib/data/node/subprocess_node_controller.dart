import 'dart:async';

import 'node_controller.dart';
import 'process_launcher.dart';

/// Resolves true once the node's IPC endpoint is ready for an app client.
typedef ReadinessProbe = Future<bool> Function();

/// [NodeController] that runs the node as a child process — `veil-cli node run`
/// — and reports it connected once its IPC socket answers. This is the
/// "hybrid: subprocess now" strategy; an embedded-FFI controller can replace it
/// later behind the same port.
///
/// The exact executable/args and the readiness probe are injected rather than
/// hard-coded, so the lifecycle (start → starting → connected, crash → error,
/// stop → stopped) is verified without a real binary.
class SubprocessNodeController implements NodeController {
  SubprocessNodeController({
    required this.executable,
    required this.args,
    required this.readinessProbe,
    this.launcher = const IoProcessLauncher(),
    this.workingDirectory,
    this.environment,
    this.readinessTimeout = const Duration(seconds: 25),
    this.pollInterval = const Duration(milliseconds: 300),
    this.exitGrace = const Duration(seconds: 5),
  });

  final String executable;
  final List<String> args;
  final ReadinessProbe readinessProbe;
  final ProcessLauncher launcher;
  final String? workingDirectory;
  final Map<String, String>? environment;
  final Duration readinessTimeout;
  final Duration pollInterval;
  final Duration exitGrace;

  final _status = StreamController<NodeStatus>.broadcast();
  NodeStatus _current = NodeStatus.stopped;
  NodeProcess? _process;
  Future<NodeProcess>? _spawning;
  Future<bool>? _terminating;
  Future<void>? _stopping;
  bool _disposed = false;
  StreamSubscription<int>? _exitWatch;
  bool _economy = false;

  @override
  NodeStatus get current => _current;

  @override
  Stream<NodeStatus> status() => _status.stream;

  void _emit(NodeStatus s) {
    _current = s;
    if (!_status.isClosed) _status.add(s);
  }

  /// Which lifecycle command is the current one.
  ///
  /// A start is a sequence of awaits — the spawn, then a readiness poll that
  /// can run for the whole timeout — and a `stop` arriving in the middle of it
  /// used to find `_process` still null, report `stopped`, and leave the start
  /// to finish: it then spawned or adopted a node and published `connected`
  /// for something the person had just stopped. A stop supersedes a start that
  /// has not finished (report17 XV17-M9).
  int _generation = 0;

  /// True when this controller is watching a node it did NOT spawn.
  ///
  /// Adoption has no handle, so `_terminate` has nothing to kill and used to
  /// report a clean `stopped` for a node that goes on running, holding the
  /// admin socket and the listen port.
  bool _adopted = false;

  @override
  Future<void> start() async {
    if (_disposed ||
        _stopping != null ||
        _terminating != null ||
        _spawning != null ||
        _current.phase == NodePhase.starting ||
        _current.phase == NodePhase.connected) {
      return;
    }
    final mine = ++_generation;
    _emit(const NodeStatus(phase: NodePhase.starting));

    var exited = false;
    try {
      // Retire an owned child before probing. It may still answer after a stop
      // timed out, or still hold the ports if the failure was during startup.
      final previousExited = _process == null || await _terminate();
      if (mine != _generation) return;
      if (!previousExited) {
        _reportUnconfirmedExit();
        return;
      }

      final alreadyReady = await readinessProbe().timeout(readinessTimeout);
      if (mine != _generation) return;
      _adopted = alreadyReady;
      if (alreadyReady) {
        _emit(const NodeStatus(phase: NodePhase.connected));
        return;
      }

      final spawn = _spawning = _spawnOwned();
      final NodeProcess process;
      try {
        process = await spawn;
      } catch (error) {
        if (mine == _generation) throw StateError('spawn failed: $error');
        await _terminate();
        return;
      } finally {
        _spawning = null;
      }
      if (mine != _generation) {
        // The stopping call may have timed out while the launcher was pending.
        // Keep ownership and reap the child when its handle finally arrives.
        await _terminate();
        return;
      }

      _exitWatch = process.exitCode.asStream().listen((code) {
        exited = true;
        if (mine == _generation) {
          _emit(
            NodeStatus(
              phase: NodePhase.error,
              message: 'node exited with code $code',
            ),
          );
        }
      });

      final clock = Stopwatch()..start();
      while (mine == _generation && !exited) {
        final remaining = readinessTimeout - clock.elapsed;
        if (remaining <= Duration.zero) break;
        final ready = await readinessProbe().timeout(remaining);
        if (mine != _generation || exited) return;
        if (ready) {
          _emit(const NodeStatus(phase: NodePhase.connected));
          return;
        }
        final delay = readinessTimeout - clock.elapsed;
        await Future<void>.delayed(delay < pollInterval ? delay : pollInterval);
      }
      if (mine != _generation || exited) return;
      throw TimeoutException('node did not become ready before timeout');
    } catch (error) {
      if (mine != _generation || exited) return;
      final terminated = await _terminate();
      if (mine != _generation) return;
      _emit(
        NodeStatus(
          phase: NodePhase.error,
          message: terminated
              ? '$error'
              : '$error. Node exit was not confirmed.',
        ),
      );
    }
  }

  Future<NodeProcess> _spawnOwned() async {
    final process = await launcher.start(
      executable,
      args,
      workingDirectory: workingDirectory,
      environment: environment,
    );
    _process = process;
    _tail.clear();
    _drains = [
      process.stdoutLines.listen(_recordLine, onError: (_) {}),
      process.stderrLines.listen(_recordLine, onError: (_) {}),
    ];
    return process;
  }

  Future<bool> _terminate() => _terminating ??= _terminateOwned().whenComplete(
    () => _terminating = null,
  );

  Future<bool> _terminateOwned() async {
    final spawn = _spawning;
    if (spawn != null) {
      try {
        final child = await spawn
            .then<NodeProcess?>((process) => process)
            .timeout(exitGrace, onTimeout: () => null);
        if (child == null) return false;
      } catch (_) {
        // The launcher failed. There may still be a process if pipe setup failed.
      }
    }

    final process = _process;
    if (process == null) return true;
    await _exitWatch?.cancel();
    _exitWatch = null;
    try {
      process.kill();
      await process.exitCode.timeout(exitGrace);
    } catch (_) {
      // Retain the process and keep draining its pipes until its exit is seen.
      return false;
    }
    _process = null;
    final drains = _drains;
    _drains = const [];
    await Future.wait(drains.map((drain) => drain.cancel()));
    return true;
  }

  void _reportUnconfirmedExit() {
    _emit(
      const NodeStatus(
        phase: NodePhase.error,
        message:
            'the node has not been seen to exit; it may still hold its socket and port',
      ),
    );
  }

  /// Bounded tail of the child's output, newest last.
  final List<String> _tail = <String>[];
  static const _tailLines = 200;
  List<StreamSubscription<String>> _drains = const [];

  void _recordLine(String line) {
    _tail.add(line);
    if (_tail.length > _tailLines) _tail.removeAt(0);
  }

  /// What the node last said before it stopped — for diagnostics.
  List<String> get outputTail => List.unmodifiable(_tail);

  @override
  Future<void> setEconomyMode(bool economy) async {
    // Records intent and nothing else — nothing reads `_economy` yet, and this
    // said the scaling was "driven through the transport
    // (VeilClient.setBackgroundMode)" as though something drove it.
    //
    // That lever is real: the plugin exposes `setBackgroundMode`, the FFI
    // exports `veil_set_background_mode`, and the daemon scales keepalives and
    // suppresses background maintenance from it. This app has never called it.
    // Its lifecycle observers cover the privacy screen and calls; neither
    // tells the node it went to the background, and the plugin has no observer
    // of its own. So the tier is not driven anywhere, by this method or by the
    // transport, and the comment made the gap look attended to (report17).
    _economy = economy;
  }

  bool get economyMode => _economy;

  @override
  Future<void> stop() =>
      _stopping ??= _stop().whenComplete(() => _stopping = null);

  Future<void> _stop() async {
    ++_generation;
    if (!await _terminate()) {
      _reportUnconfirmedExit();
      return;
    }
    if (_adopted) {
      try {
        if (await readinessProbe().timeout(readinessTimeout)) {
          _emit(
            const NodeStatus(
              phase: NodePhase.error,
              message:
                  'this node was adopted, not started here, so it cannot be '
                  'stopped from the app; it is still running',
            ),
          );
          return;
        }
      } catch (error) {
        _emit(
          NodeStatus(
            phase: NodePhase.error,
            message: 'could not check whether the adopted node stopped: $error',
          ),
        );
        return;
      }
      _adopted = false;
    }
    _emit(NodeStatus.stopped);
  }

  Future<void> dispose() async {
    _disposed = true;
    await stop();
    await _status.close();
  }
}
