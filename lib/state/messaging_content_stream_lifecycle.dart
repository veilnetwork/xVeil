part of 'messaging_core.dart';

/// [peer] is the name the initiator arrived under; [provenance] is what this
/// device knows about that name (audit X/V-01). Both travel together so a
/// handler cannot read the name without the evidence sitting next to it.
typedef _InboundContentStreamHandler =
    void Function(
      NodeId peer,
      SenderProvenance provenance,
      ReliableStream stream,
    );

enum _InboundContentRoute { anonymous, direct }

typedef _AcceptContentStream =
    Future<({ReliableStream stream, NodeId src, SenderProvenance provenance})?>
    Function();

/// One accept loop per route on a transport, independent of a particular
/// [MessagingService] instance. The two routes have separate native queues.
///
/// Riverpod can replace a messaging service synchronously while its previous
/// async `dispose()` is still unwinding.  When every service owns its own
/// polling `acceptStream`, the old native accept can remain parked for two
/// seconds, race the replacement and consume its first inbound stream.  This
/// broker keeps the polling owner stable and atomically hands accepted streams
/// to the latest lease instead.
class _InboundContentStreamBroker {
  _InboundContentStreamBroker._(this._transport);

  static final Expando<_InboundContentStreamBroker> _byTransport =
      Expando<_InboundContentStreamBroker>('xveil-content-stream-broker');

  static _InboundContentStreamBroker forTransport(StreamTransport transport) =>
      _byTransport[transport] ??= _InboundContentStreamBroker._(transport);

  final StreamTransport _transport;
  _InboundContentStreamLeaseState? _current;
  final _accepting = <_InboundContentRoute>{};
  final _terminal = <_InboundContentRoute>{};
  static const _acceptTimeout = Duration(seconds: 2);
  static const _acceptRetryDelay = Duration(milliseconds: 200);

  _InboundContentStreamLease attach({
    required bool acceptP2P,
    required _InboundContentStreamHandler onAnonymous,
    required _InboundContentStreamHandler onP2P,
  }) {
    final token = Object();
    _current = _InboundContentStreamLeaseState(
      token: token,
      acceptP2P: acceptP2P,
      onAnonymous: onAnonymous,
      onP2P: onP2P,
    );
    _ensureLoops();
    return _InboundContentStreamLease(this, token);
  }

  void _detach(Object token) {
    if (identical(_current?.token, token)) _current = null;
  }

  void _ensureLoops() {
    _startLoop(
      _InboundContentRoute.anonymous,
      () => _transport.acceptStream(timeout: _acceptTimeout),
    );
    final transport = _transport;
    if (transport is P2PStreamTransport) {
      final direct = transport as P2PStreamTransport;
      _startLoop(
        _InboundContentRoute.direct,
        () => direct.acceptP2PStream(timeout: _acceptTimeout),
      );
    }
  }

  void _startLoop(_InboundContentRoute route, _AcceptContentStream accept) {
    if (_terminal.contains(route) || _handler(route) == null || !_accepting.add(route)) return;
    unawaited(
      _run(route, accept).whenComplete(() {
        _accepting.remove(route);
        // A new lease can arrive while a disabled route is unwinding.
        _startLoop(route, accept);
      }),
    );
  }

  _InboundContentStreamHandler? _handler(_InboundContentRoute route) {
    final lease = _current;
    if (lease == null) return null;
    return switch (route) {
      _InboundContentRoute.anonymous => lease.onAnonymous,
      _InboundContentRoute.direct => lease.acceptP2P ? lease.onP2P : null,
    };
  }

  Future<void> _run(
    _InboundContentRoute route,
    _AcceptContentStream accept,
  ) async {
    while (_handler(route) != null) {
      final waiting = Stopwatch()..start();
      try {
        final accepted = await accept();
        if (accepted == null) {
          // A closed native queue can answer immediately instead of waiting
          // for the timeout. Avoid polling it in a tight loop.
          final delay = _acceptRetryDelay - waiting.elapsed;
          if (delay > Duration.zero && _handler(route) != null) {
            await Future<void>.delayed(delay);
          }
          continue;
        }
        final handler = _handler(route);
        try {
          if (handler == null) {
            await _abort(accepted.stream);
          } else {
            handler(accepted.src, accepted.provenance, accepted.stream);
          }
        } catch (_) {
          await _abort(accepted.stream);
        }
      } on LocalIpcClosed {
        _terminal.add(route);
        return;
      } catch (e) {
        if (_handler(route) == null) return;
        devLog(() => 'xVeil[content]: ${route.name} stream accept failed: $e');
        await Future<void>.delayed(_acceptRetryDelay);
      }
    }
  }

  static Future<void> _abort(ReliableStream stream) async {
    try {
      await stream.abort().timeout(const Duration(seconds: 2));
    } catch (_) {}
  }
}

class _InboundContentStreamLeaseState {
  const _InboundContentStreamLeaseState({
    required this.token,
    required this.acceptP2P,
    required this.onAnonymous,
    required this.onP2P,
  });

  final Object token;
  final bool acceptP2P;
  final _InboundContentStreamHandler onAnonymous;
  final _InboundContentStreamHandler onP2P;
}

class _InboundContentStreamLease {
  _InboundContentStreamLease(this._broker, this._token);

  final _InboundContentStreamBroker _broker;
  final Object _token;
  bool _closed = false;

  void close() {
    if (_closed) return;
    _closed = true;
    _broker._detach(_token);
  }
}

/// Owns every background reliable-stream task started by one messaging service.
/// Detaching the broker lease is synchronous; aborting and joining native
/// streams is asynchronous and completed by [dispose].
class _MessagingContentStreamLifecycle {
  _MessagingContentStreamLifecycle(this._destinationIoTimeout);

  final Duration _destinationIoTimeout;
  _InboundContentStreamLease? _lease;
  bool _closing = false;
  final Completer<void> _closingSignal = Completer<void>();
  final _destinationWaiters = <void Function()>{};

  final _serveStreams = <_ContentStreamShutdown>{};
  final Set<Future<void>> _serveJobs = <Future<void>>{};
  final Map<String, Set<_TrackedPullStream>> _pullStreams = {};
  final Map<String, _ContentPullOperation> _pullOperations = {};
  final Set<Future<void>> _pullJobs = <Future<void>>{};

  bool get closing => _closing;

  void attach(
    StreamTransport transport, {
    required bool acceptP2P,
    required _InboundContentStreamHandler onAnonymous,
    required _InboundContentStreamHandler onP2P,
  }) {
    if (_closing || _lease != null) return;
    _lease = _InboundContentStreamBroker.forTransport(
      transport,
    ).attach(acceptP2P: acceptP2P, onAnonymous: onAnonymous, onP2P: onP2P);
  }

  void runServe(
    ReliableStream stream,
    Future<void> Function(_ContentStreamShutdown) body,
  ) {
    if (_closing) {
      unawaited(_abort(stream));
      return;
    }
    final shutdown = _ContentStreamShutdown(stream);
    _serveStreams.add(shutdown);
    late final Future<void> job;
    job = Future<void>.sync(() => body(shutdown)).whenComplete(() {
      _serveStreams.remove(shutdown);
      _serveJobs.remove(job);
    });
    _serveJobs.add(job);
    unawaited(job.catchError((_) {}));
  }

  void runPull(Future<void> Function() body) {
    if (_closing) return;
    late final Future<void> job;
    job = Future<void>.sync(body).whenComplete(() => _pullJobs.remove(job));
    _pullJobs.add(job);
    unawaited(job.catchError((_) {}));
  }

  _TrackedPullStream trackPull(
    String contentId,
    ReliableStream stream, {
    required Future<bool> Function(Future<void>)? directAllowed,
    required DiagnosticFileActivity activity,
  }) {
    late final _TrackedPullStream tracked;
    tracked = _TrackedPullStream(stream, directAllowed, activity, () {
      final active = _pullStreams[contentId];
      active?.remove(tracked);
      if (active?.isEmpty ?? false) _pullStreams.remove(contentId);
    });
    if (_closing) {
      unawaited(tracked.abort());
      return tracked;
    }
    _pullStreams.putIfAbsent(contentId, () => {}).add(tracked);
    return tracked;
  }

  /// Tie route selection, transport opens and sequential pulls to retirement.
  Future<T?> withPullOperation<T>(
    String contentId,
    Future<T?> Function(Completer<void> retired) run,
  ) async {
    if (_closing) return null;
    final operation = _pullOperations.putIfAbsent(
      contentId,
      _ContentPullOperation.new,
    );
    operation.users++;
    try {
      return await run(operation.retired);
    } finally {
      if (--operation.users == 0 &&
          identical(_pullOperations[contentId], operation)) {
        retirePull(contentId);
      }
    }
  }

  void retirePull(String contentId) {
    _pullOperations.remove(contentId)?.retired.complete();
  }

  /// The destination is an external file. A late filesystem completion owns
  /// only its captured handle and must not keep the profile open.
  Future<bool> waitForDestination(Future<void> operation) => Future.any([
    operation.then((_) => true),
    _closingSignal.future.then((_) => false),
  ]);

  Future<T> destinationIo<T>(
    String path,
    String operation,
    Future<T> Function() run,
  ) async {
    if (_closing) throw const _DownloadPreparationRetired();
    final result = Completer<T>();
    void retire() {
      if (!result.isCompleted) {
        result.completeError(const _DownloadPreparationRetired());
      }
    }

    _destinationWaiters.add(retire);
    try {
      unawaited(
        Future<T>.sync(run).then<void>(
          (value) {
            if (!result.isCompleted) result.complete(value);
          },
          onError: (Object error, StackTrace stack) {
            if (!result.isCompleted) result.completeError(error, stack);
          },
        ),
      );
      return await result.future.timeout(
        _destinationIoTimeout,
        onTimeout: () => throw FileSystemException(
          'Download destination did not respond to $operation',
          path,
        ),
      );
    } finally {
      _destinationWaiters.remove(retire);
    }
  }

  Future<T> sourceIo<T>(
    Future<T> Function() run, {
    void Function(T)? lateResult,
  }) async {
    if (_closing) throw StateError('file source retired');
    final result = Completer<T>();
    void retire() {
      if (!result.isCompleted) {
        result.completeError(StateError('file source retired'));
      }
    }

    _destinationWaiters.add(retire);
    try {
      unawaited(
        Future<T>.sync(run).then<void>(
          (value) {
            if (result.isCompleted) {
              lateResult?.call(value);
            } else {
              result.complete(value);
            }
          },
          onError: (Object error, StackTrace stack) {
            if (!result.isCompleted) result.completeError(error, stack);
          },
        ),
      );
      final timer = Timer(const Duration(seconds: 15), () {
        if (!result.isCompleted) {
          result.completeError(TimeoutException('file source I/O'));
        }
      });
      try {
        return await result.future;
      } finally {
        timer.cancel();
      }
    } finally {
      _destinationWaiters.remove(retire);
    }
  }

  Future<void> abortPulls(String contentId) async {
    retirePull(contentId);
    final streams = _pullStreams[contentId]?.toList(growable: false);
    if (streams == null) return;
    await Future.wait([for (final stream in streams) _abort(stream)]);
  }

  /// Bound one transport attempt so the caller can try another route. The
  /// native future cannot be cancelled, so a handle returned after timeout or
  /// service shutdown is aborted.
  Future<ReliableStream?> awaitOpen(
    Future<ReliableStream?> Function() open, {
    required Duration timeout,
    Future<void>? stop,
  }) async {
    if (_closing) return null;
    final outcome = Future<ReliableStream?>.sync(open).then<_StreamOpenOutcome>(
      (stream) => _StreamOpenOutcome(stream: stream),
      onError: (Object error) {
        devLog(() => 'xVeil[content]: transport stream open failed: $error');
        return const _StreamOpenOutcome();
      },
    );
    final timeoutSignal = Completer<_StreamOpenOutcome>();
    const retired = _StreamOpenOutcome(cancelled: true);
    final timeoutTimer = Timer(timeout, () => timeoutSignal.complete(retired));
    late final _StreamOpenOutcome result;
    try {
      result = await Future.any([
        outcome,
        _closingSignal.future.then((_) => retired),
        if (stop != null) stop.then((_) => retired),
        timeoutSignal.future,
      ]);
    } finally {
      timeoutTimer.cancel();
    }
    if (result.cancelled) {
      unawaited(_abortLateOpen(outcome));
      return null;
    }
    final stream = result.stream;
    if (_closing && stream != null) {
      await _abort(stream);
      return null;
    }
    return stream;
  }

  Future<void> dispose() async {
    if (_closing) return;
    _closing = true;
    _closingSignal.complete();
    for (final retire in _destinationWaiters) {
      retire();
    }
    for (final contentId in _pullOperations.keys.toList(growable: false)) {
      retirePull(contentId);
    }
    _lease?.close();
    _lease = null;

    await Future.wait([
      for (final shutdown in _serveStreams.toList(growable: false))
        _settle(shutdown.abort()),
      for (final streams in _pullStreams.values)
        for (final stream in streams.toList(growable: false)) _abort(stream),
    ]);
    await Future.wait([
      for (final job in _serveJobs.toList(growable: false)) _settle(job),
      for (final job in _pullJobs.toList(growable: false)) _settle(job),
    ]);
    _serveStreams.clear();
    _serveJobs.clear();
    _pullStreams.clear();
    _pullJobs.clear();
  }

  static Future<void> _abort(ReliableStream stream) async {
    try {
      await stream.abort().timeout(const Duration(seconds: 2));
    } catch (_) {}
  }

  static Future<void> _settle(Future<void> job) async {
    try {
      await job;
    } catch (_) {}
  }

  static Future<void> _abortLateOpen(Future<_StreamOpenOutcome> outcome) async {
    final result = await outcome;
    if (result.stream != null) await _abort(result.stream!);
  }
}

class _StreamOpenOutcome {
  const _StreamOpenOutcome({this.stream, this.cancelled = false});

  final ReliableStream? stream;
  final bool cancelled;
}

class _ContentPullOperation {
  final retired = Completer<void>();
  int users = 0;
}

/// Local route policy changed after opening. The file may still be available
/// over an independently authorized anonymous stream.
class _DirectPullDenied implements Exception {
  const _DirectPullDenied();
}

/// Registers a receive-side stream until it closes or aborts. This gives a
/// user cancellation a concrete native handle to interrupt even while Dart is
/// blocked in [ReliableStream.read].
class _TrackedPullStream implements ConnectionAwareReliableStream {
  _TrackedPullStream(
    this._inner,
    this._directAllowed,
    this._activity,
    this._onDone,
  ) : _shutdown = _ContentStreamShutdown(_inner);

  final ReliableStream _inner;
  final Future<bool> Function(Future<void>)? _directAllowed;
  Completer<void>? _checking;
  bool get direct => _directAllowed != null;
  int _sinceCheck = 0;
  final DiagnosticFileActivity _activity;
  final void Function() _onDone;
  bool _done = false;
  final _ContentStreamShutdown _shutdown;

  @override
  bool get isConnected {
    if (_done) throw StateError('content stream already closed');
    final inner = _inner;
    return inner is ConnectionAwareReliableStream ? inner.isConnected : true;
  }

  Future<void> _checkDirect() async {
    if (_done || _shutdown._aborting != null) {
      throw StateError('content stream already closed');
    }
    // Reads and credit writes are serialized. Give each check its own signal
    // so completed checks never accumulate on a long-lived abort future.
    final retired = _checking = Completer<void>();
    try {
      final allowed = await _directAllowed!(retired.future);
      if (retired.isCompleted) throw StateError('content stream cancelled');
      if (!allowed) throw const _DirectPullDenied();
      _sinceCheck = 0;
    } finally {
      _checking = null;
    }
  }

  @override
  Future<void> write(Uint8List data, {bool Function()? canRequest}) async {
    // Includes the content ID after the open grace and every credit ACK.
    if (direct) await _checkDirect();
    if (_done || _shutdown._aborting != null || canRequest?.call() == false) {
      throw StateError('content stream request cancelled');
    }
    await _inner.write(data);
  }

  @override
  Future<Uint8List> read({int maxBytes = 64 * 1024}) async {
    // Legacy streams have no ACK boundary. Limit them to the same amount
    // between checks without consulting storage on every native fragment.
    if (direct) {
      if (_sinceCheck >= ContentStreamCredit.ackBytes) await _checkDirect();
      final remaining = ContentStreamCredit.ackBytes - _sinceCheck;
      if (maxBytes > remaining) maxBytes = remaining;
    }
    if (_done || _shutdown._aborting != null) {
      throw StateError('content stream already closed');
    }
    final bytes = await _activity.measureTransportRead(
      () => _inner.read(maxBytes: maxBytes),
    );
    if (direct) _sinceCheck += bytes.length;
    return bytes;
  }

  @override
  Future<void> close() async {
    if (_done) return;
    try {
      await _shutdown.close();
    } finally {
      if (_shutdown._aborting == null) _finish();
    }
  }

  @override
  Future<void> abort() async {
    if (_done) return;
    final checking = _checking;
    if (checking != null && !checking.isCompleted) checking.complete();
    try {
      await _shutdown.abort();
    } finally {
      _finish();
    }
  }

  void _finish() {
    if (_done) return;
    _done = true;
    _onDone();
  }
}

/// Allow an explicit abort to release a caller waiting for graceful FIN.
/// Keep the underlying stream's read/write capabilities intact on both sides.
class _ContentStreamShutdown {
  _ContentStreamShutdown(this._stream);

  final ReliableStream _stream;
  final _aborted = Completer<void>();
  Future<void>? _closing;
  Future<void>? _aborting;

  /// Graceful close must follow the negotiated wrapper, which may own
  /// outstanding protocol acknowledgements. Abort still targets the original
  /// transport so disposal can retire a blocked graceful close immediately.
  Future<void> close([ReliableStream? negotiated]) {
    final abort = _aborting;
    if (abort != null) return abort;
    return _closing ??= Future.any<void>([
      Future<void>.sync((negotiated ?? _stream).close),
      _aborted.future,
    ]);
  }

  Future<void> abort() => _aborting ??= Future<void>.sync(_stream.abort)
      .timeout(
        const Duration(seconds: 2),
        onTimeout: () {
          devLog(() => 'xVeil[content]: stream abort deadline reached');
        },
      )
      .whenComplete(_aborted.complete);
}
