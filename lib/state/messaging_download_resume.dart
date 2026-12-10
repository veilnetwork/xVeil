part of 'messaging_core.dart';

/// Ownership of one asynchronous download preparation, before its setup call
/// returns. This is independent of a CID's cancel latch, which a retry clears.
class _DownloadPreparationRetired implements Exception {
  const _DownloadPreparationRetired();
}

/// The layout claims a durable registry, but a complete copy is unavailable.
/// Source-owned type/message only: no CID, destination, bytes or exception text.
class _IncompleteDownloadResumeRegistry extends StateError {
  _IncompleteDownloadResumeRegistry()
    : super('Download resume registry is incomplete');
}

enum _DownloadRegistryReadFailure { unavailable, invalid }

enum _DownloadPauseCause {
  sourceUnavailable,
  localFailure,
  calendarAge,
  elapsedAge,
}

class _DownloadCancellation {
  final outcome = Completer<AsyncError?>();
  Timer? retry;
  int attempts = 0;
}

class _DownloadCompletion {
  _DownloadCompletion(this.intent);

  final _PendingDownload intent;
  Timer? retry;
  int attempts = 0;
}

class _StoredDownloadFinalization {
  _StoredDownloadFinalization(this.finish);

  final Future<void> Function(bool Function()) finish;
  Timer? retry;
  int attempts = 0;
}

class _DownloadPreparation {
  _DownloadPreparation(
    this.token, this.isCurrent, this.finish, this.userInitiated,
  );
  final Object token;
  final bool userInitiated;
  final bool Function() isCurrent;
  final void Function() finish;

  Future<T> wait<T>(Future<T> Function() operation) async {
    if (!isCurrent()) throw const _DownloadPreparationRetired();
    try {
      final value = await operation();
      if (!isCurrent()) throw const _DownloadPreparationRetired();
      return value;
    } catch (_) {
      if (!isCurrent()) throw const _DownloadPreparationRetired();
      rethrow;
    }
  }
}

typedef _ScheduledDownloadResume = ({
  Timer timer,
  DateTime dueAt,
  bool sourceFailure,
});

typedef _StoredRepairOfferWait = ({
  Map<NodeId, Object> contacts,
  Completer<(NodeId, ContentManifest)?> result,
});

/// Durable auto-resume state machine for interrupted content downloads.
///
/// The byte-transfer engine owns manifests, ranges and sinks. This collaborator
/// owns durable intent, retry/parking timers, liveness wake-ups and active-pull
/// admission so only one component can schedule a background retry.
class _MessagingDownloadResume {
  _MessagingDownloadResume(this._owner);

  final MessagingService _owner;

  // The fallback messaging provider also exists before unlock. An idle
  // background reader must not diagnose that expected state as a broken
  // download registry. Explicit requests retain their strict storage checks.
  bool get _canResume => !_owner._disposed && _owner._storage.isOpen;

  static const String _pendingDownloadsKey = 'pending_downloads';
  static const String _pendingDownloadsFile = 'download-resume.registry.v1';
  static const String _fileLayout = 'file:v1';
  static const int _resumeParkAfterAttempts = 8;
  static const _automaticRetryAge = Duration(days: 14);
  static const _calendarRecheckInterval = Duration(minutes: 1);
  Future<BootSessionClock?>? _bootClockRead;
  BootSessionClock? _bootClock;

  Future<BootSessionClock?> _readBootClock() =>
      _bootClockRead ??= Future<BootSessionClock?>.sync(
        _owner._downloadBootClockReader,
      ).timeout(const Duration(seconds: 2)).then(
        (clock) => _bootClock = clock,
        onError: (Object _, StackTrace _) => null,
      );

  _DownloadPauseCause? _retryAgePause(_PendingDownload pending, DateTime wall) {
    final age = pending.retryElapsedStamp?.age(
      _bootClock,
      pending.retryRequestedAt.millisecondsSinceEpoch,
    );
    if (age != null) {
      return age > _automaticRetryAge ? _DownloadPauseCause.elapsedAge : null;
    }
    return wall.difference(pending.retryRequestedAt) > _automaticRetryAge
        ? _DownloadPauseCause.calendarAge
        : null;
  }

  bool _pausedForAge(String contentId) =>
      _parked[contentId] == _DownloadPauseCause.calendarAge ||
      _parked[contentId] == _DownloadPauseCause.elapsedAge;

  Map<String, _PendingDownload>? _pendingCache;
  final _resumeReads = AsyncReadScope();
  _DownloadRegistryReadFailure? _pendingReadFailure;
  Timer? _pendingReadRetry;
  Timer? _calendarRecheck;
  int _pendingReadAttempts = 0;
  bool _layoutMarked = false;
  Future<void> _writeChain = Future.value();
  final Map<String, _ScheduledDownloadResume> _timers = {};
  final Map<String, int> _attempts = {};
  final Map<String, Set<NodeId>> _datagramFailureOrder = {};
  final Map<String, DateTime> _progressAt = {};
  final Map<String, ({DateTime latest, DateTime? holder})>
  _sourceWakeDuringPull = {};
  // Identity tokens fence resumptions still awaiting an external opener/read.
  // A stale continuation may close its own sink, never retire a newer slot.
  final Map<String, Object> _inFlight = {};
  final Map<String, Object> _preparations = {};
  final Map<String, Object> _automaticOffers = {};
  final Map<String, _DownloadCancellation> _cancellations = {};
  final Map<String, _DownloadCompletion> _completions = {};
  final Map<String, _StoredDownloadFinalization> _storedFinalizations = {};
  final Map<String, _StoredRepairOfferWait> _storedRepairOffers = {};
  final Map<String, _DownloadPauseCause> _parked = {};
  final Set<String> _rejectedStoredCopies = {};
  final Map<String, Object> _persistedManifests = {};
  final Map<String, int> _activePullCount = {};

  StreamSubscription<_ContentDownloadFailure>? _failedSub;

  final _resumeChanges =
      StreamController<Map<String, ContentResumeState>>.broadcast();
  final _destinationNeedsSelection = StreamController<String>.broadcast();
  final _destinationAccessDenied = StreamController<String>.broadcast();
  final _reportedAccessDenied = <String>{};

  Stream<String> get destinationAccessDenied => _destinationAccessDenied.stream;

  Stream<String> get destinationNeedsSelection =>
      _destinationNeedsSelection.stream;

  bool reportDestinationWriteDenied(
    String contentId,
    FileSystemException error, {
    String? path,
  }) {
    if (!fileSystemWriteDenied(error)) return false;
    final destination = path ?? error.path;
    if (destination != null &&
        !_destinationAccessDenied.isClosed &&
        _reportedAccessDenied.add(contentId)) {
      _destinationAccessDenied.add(destination);
    }
    return true;
  }

  Map<String, ContentResumeState> _lastResumeState = const {};

  Duration startDelay = const Duration(seconds: 8);
  Duration backoffBase = const Duration(seconds: 10);
  Duration backoffCap = const Duration(minutes: 10);
  Duration liveGrace = const Duration(seconds: 10);

  Future<VeilPlainFileSink?> Function(String path, {bool resume})?
  _testPlainFileSinkOpener;

  Future<VeilPlainFileSink?> Function(String path, {bool resume})
  get plainFileSinkOpener =>
      _testPlainFileSinkOpener ?? veilPlainFileSinkOpener;
  set plainFileSinkOpener(
    Future<VeilPlainFileSink?> Function(String path, {bool resume}) value,
  ) => _testPlainFileSinkOpener = value;

  Stream<Map<String, ContentResumeState>> get resumeState =>
      Stream.multi((events) {
        final subscription = _resumeChanges.stream.listen(
          events.add,
          onDone: events.close,
        );
        events.onCancel = subscription.cancel;
        events.add(_lastResumeState);
      });

  /// Replace suspended preparation and manifest waits before choosing a new sink.
  void beginUserRequest(String contentId) {
    forgetAutomaticOffer(contentId);
    _cancellations.remove(contentId)?.retry?.cancel();
    _inFlight.remove(contentId);
    _preparations.remove(contentId);
    _sourceWakeDuringPull.remove(contentId);
    _datagramFailureOrder.remove(contentId);
    _reportedAccessDenied.remove(contentId);
    _retireStoredRepairOffer(contentId);
    _rejectedStoredCopies.remove(contentId);
    _owner._contentStreams.retirePull(contentId);
    _owner._contentAvailability.cancelReoffers(contentId);
    _owner._contentAvailability.retireReofferWait(contentId);
    _owner._cancelledDownloads.remove(contentId);
    _unpark(contentId);
  }

  _DownloadPreparation? prepare(
    String contentId, {
    required bool userInitiated,
  }) {
    if (_owner._disposed) return null;
    if (userInitiated) {
      beginUserRequest(contentId);
    } else if (_owner._cancelledDownloads.contains(contentId) ||
        _pausedForAge(contentId) ||
        _preparations.containsKey(contentId)) {
      return null; // an explicit preparation already owns this content
    }
    final token = Object();
    _preparations[contentId] = token;
    return _DownloadPreparation(
      token,
      () =>
          !_owner._disposed &&
          !_owner._cancelledDownloads.contains(contentId) &&
          (userInitiated || !_pausedForAge(contentId)) &&
          identical(_preparations[contentId], token),
      () {
        if (identical(_preparations[contentId], token)) {
          _preparations.remove(contentId);
        }
      },
      userInitiated,
    );
  }

  Future<String?> cancel(
    String contentId, {
    required bool discardPartial,
  }) async {
    final pendingCancellation = _cancellations[contentId];
    if (pendingCancellation != null) {
      final failure = await pendingCancellation.outcome.future;
      if (failure != null && _owner._cancelledDownloads.contains(contentId)) {
        Error.throwWithStackTrace(failure.error, failure.stackTrace);
      }
      return null; // the first caller owns any partial destination
    }
    final cancellation = _DownloadCancellation();
    _cancellations[contentId] = cancellation;
    bool isCurrent() => _ownsCancellation(contentId, cancellation);

    final discardUnfinished = discardPartial && !_isComplete(contentId);
    _inFlight.remove(contentId);
    _preparations.remove(contentId);
    _owner._cancelledDownloads.add(contentId);
    _owner._contentAvailability.cancelReoffers(contentId);
    _owner._clearGroupPullSources(contentId);
    final destinationSink = _owner._fetchSavePath[contentId]?.sink;
    final savedPath = _owner._forgetFetchSavePath(contentId);
    final parkedSink = _owner._contentAvailability.takePending(contentId);
    final fetch = _owner._contentFetching.take(contentId);

    final sinks = <_FetchSink>{?parkedSink, ?fetch?.sink, ?destinationSink};
    Future<void> closeCancelledPulls() async {
      await _owner._contentStreams.abortPulls(contentId);
      // Give outstanding reads time to observe cancellation. If the user
      // starts over, only close sinks captured by this cancellation.
      final elapsed = Stopwatch()..start();
      while (isCurrent() &&
          (_activePullCount[contentId] ?? 0) > 0 &&
          elapsed.elapsed < const Duration(seconds: 2)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      for (final sink in sinks) {
        try {
          await sink.close();
        } catch (_) {}
      }
    }

    AsyncError? failure;
    var discardPending = false;
    try {
      final removal = _removeCancelledIntent(contentId, cancellation);
      _clearRetryState(contentId);
      final closing = closeCancelledPulls();
      final closed = closing
          .then((_) => true)
          .timeout(const Duration(seconds: 2), onTimeout: () => false);
      await Future.wait<void>([removal, closed]);
      final cancelledIntent = await removal;
      // The UI can delete a returned path. A newer attempt may have reused it
      // even if its transfer has already completed.
      if (!isCurrent()) return null;
      final finishedClosing = await closed;
      if (cancelledIntent?.externalPath case final path?
          when discardUnfinished) {
        void discard() => discardPlainDownloadDestination(
          path,
          cancelledIntent?.destinationIdentity,
        );
        if (finishedClosing) {
          discard();
        } else {
          // A slow flush keeps its handle alive. The cancelled transfer can
          // disappear now, but only its still-current owner may discard later.
          discardPending = true;
          unawaited(
            closing
                .then((_) {
                  if (isCurrent()) discard();
                })
                .whenComplete(() {
                  if (isCurrent()) _cancellations.remove(contentId);
                })
                .catchError((Object error, StackTrace stack) {
                  _report(
                    'download-cancel-cleanup',
                    cause: error,
                    stack: stack,
                  );
                }),
          );
        }
      }
      return finishedClosing ? savedPath : null;
    } catch (error, stack) {
      if (!isCurrent()) return null;
      failure = AsyncError(error, stack);
      _scheduleCancellationWrite(contentId, cancellation, failure);
      rethrow;
    } finally {
      if (isCurrent()) {
        _emitResumeState();
        if (!_owner._contentCancelled.isClosed) {
          _owner._contentCancelled.add(contentId);
        }
        _owner._signal();
        if (cancellation.retry == null && !discardPending) {
          _cancellations.remove(contentId);
        }
      }
      cancellation.outcome.complete(failure);
    }
  }

  bool _ownsCancellation(
    String contentId,
    _DownloadCancellation cancellation,
  ) => !_owner._disposed && identical(_cancellations[contentId], cancellation);

  Future<_PendingDownload?> _removeCancelledIntent(
    String contentId,
    _DownloadCancellation cancellation,
  ) async {
    _PendingDownload? removed;
    await _removePending(
      contentId,
      isCurrent: () => _ownsCancellation(contentId, cancellation),
      matches: (intent) {
        removed = intent;
        return true;
      },
    );
    return removed;
  }

  void _scheduleCancellationWrite(
    String contentId,
    _DownloadCancellation cancellation,
    AsyncError failure,
  ) {
    _report(
      'download-cancel-write',
      cause: failure.error,
      stack: failure.stackTrace,
    );
    if (!_canResume ||
        _pendingReadFailure == _DownloadRegistryReadFailure.invalid) {
      return;
    }
    cancellation.retry = Timer(_retryDelay(++cancellation.attempts), () {
      unawaited(_retryCancellationWrite(contentId, cancellation));
    });
  }

  Future<void> _retryCancellationWrite(
    String contentId,
    _DownloadCancellation cancellation,
  ) async {
    if (!_ownsCancellation(contentId, cancellation)) return;
    cancellation.retry = null;
    try {
      if (!_canResume) return;
      // A late retry only updates the queue. The user may have edited the
      // partial file since the first cancellation was refused.
      await _removeCancelledIntent(contentId, cancellation);
    } catch (error, stack) {
      if (_ownsCancellation(contentId, cancellation)) {
        _scheduleCancellationWrite(
          contentId,
          cancellation,
          AsyncError(error, stack),
        );
      }
    } finally {
      if (_ownsCancellation(contentId, cancellation) &&
          cancellation.retry == null) {
        _cancellations.remove(contentId);
      }
    }
  }

  Future<int> clearPending() async {
    _inFlight.clear();
    _preparations.clear();
    final pending = await _pendingDownloads();
    if (_pendingReadFailure != null) {
      throw StateError('Download resume state unavailable');
    }
    final count = pending.length;
    for (final scheduled in _timers.values) {
      scheduled.timer.cancel();
    }
    _timers.clear();
    _attempts.clear();
    _datagramFailureOrder.clear();
    _progressAt.clear();
    _sourceWakeDuringPull.clear();
    _parked.clear();
    _armCalendarRecheck();
    _reportedAccessDenied.clear();
    _rejectedStoredCopies.clear();
    _persistedManifests.clear();
    await _mutatePending((map) => map.clear());
    _stopPendingReadRetry();
    return count;
  }

  Future<List<String>> pendingContentIds() async {
    final pending = await _pendingDownloads();
    if (_pendingReadFailure != null) {
      throw StateError('Download resume state unavailable');
    }
    return pending.keys.toList(growable: false);
  }

  static const _resumeReadDeadline = Duration(seconds: 2);

  Future<T> _resumeProbe<T>(Object key, Future<T> Function() action) =>
      _resumeReads.read(
        key,
        action,
        _resumeReadDeadline,
        onClosed: () => throw StateError('download resume closing'),
      );

  Future<Map<String, _PendingDownload>> _pendingDownloads() async {
    final cached = _pendingCache;
    if (cached != null) return cached;
    try {
      return await _resumeProbe('registry', _loadPending);
    } catch (error, stack) {
      // An unavailable registry is NOT an empty, writable registry. Keep the
      // actual read owned until it settles and let callers retry from disk.
      if (_pendingCache case final recovered?) return recovered;
      _pendingReadFailure = _DownloadRegistryReadFailure.unavailable;
      if (_canResume) {
        _report('download-resume-read', cause: error, stack: stack);
      }
      return {};
    }
  }

  void _report(String kind, {Object? cause, StackTrace? stack}) {
    const message = 'Download resume state could not be saved or read';
    // Keep useful failure categories/errno without retaining the original
    // FormatException.source or filesystem message/path, even in the RAM UI.
    final Object safeError = switch (cause) {
      _IncompleteDownloadResumeRegistry() =>
        _IncompleteDownloadResumeRegistry(),
      FormatException() => const FormatException(message),
      FileSystemException(:final osError) => FileSystemException(
        message,
        null,
        osError == null
            ? null
            : OSError('operation refused', osError.errorCode),
      ),
      _ => StateError(message),
    };
    errorJournal.record(
      kind: kind,
      error: safeError,
      stack: stack,
      atMs: DateTime.now().millisecondsSinceEpoch,
    );
  }

  Future<Map<String, _PendingDownload>> _loadPending() async {
    final map = <String, _PendingDownload>{};
    var readingStorage = true;
    try {
      final stored = await _owner._storage.loadFile(_pendingDownloadsFile);
      if (_owner._disposed) {
        _pendingReadFailure = _DownloadRegistryReadFailure.unavailable;
        return map;
      }
      String? legacy;
      try {
        legacy = await _owner._storage.getSetting(_pendingDownloadsKey);
      } catch (error, stack) {
        if (stored == null) rethrow;
        // The file is authoritative once committed. Its legacy marker can
        // be repaired on the next write, even if its old value is unreadable.
        if (_canResume) {
          _report('download-resume-layout-read', cause: error, stack: stack);
        }
      }
      if (_owner._disposed) {
        _pendingReadFailure = _DownloadRegistryReadFailure.unavailable;
        return map;
      }
      _layoutMarked = legacy == _fileLayout;
      if (stored == null &&
          (_layoutMarked ||
              await _owner._storage.hasFile(_pendingDownloadsFile))) {
        throw _IncompleteDownloadResumeRegistry();
      }
      if (_owner._disposed) {
        _pendingReadFailure = _DownloadRegistryReadFailure.unavailable;
        return map;
      }
      readingStorage = false;
      final raw = stored == null ? legacy : utf8.decode(stored);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is! List) {
          throw const FormatException('Invalid pending download registry');
        }
        for (final entry in decoded) {
          final pending = entry is Map<String, dynamic>
              ? _PendingDownload.fromJson(entry)
              : null;
          if (pending == null) {
            throw const FormatException('Invalid pending download');
          }
          map[pending.contentId] = pending;
        }
      }
      if (map.values.any((pending) => pending.retryElapsedStamp != null)) {
        await _readBootClock();
      }
      if (_owner._disposed) {
        _pendingReadFailure = _DownloadRegistryReadFailure.unavailable;
        return {};
      }
      _pendingReadFailure = null;
      _pendingCache = map;
      // The local calendar can be corrected by years. Do not discard an
      // explicit user's durable request based on that reading. Preserve the
      // age limit for automatic retries, using same-boot evidence when
      // available and recoverable calendar fallback for older records.
      final now = _owner._now();
      for (final entry in map.entries) {
        final cause = _retryAgePause(entry.value, now);
        if (cause != null) _parked[entry.key] = cause;
      }
      _armCalendarRecheck();
      _emitResumeState();
      return map;
    } catch (error, stack) {
      // Preserve the durable bytes and leave the cache empty so a later read
      // can recover. A storage exception merits a retry. Bytes already read
      // and found invalid require a change before a retry can succeed.
      _pendingReadFailure =
          readingStorage &&
              error is! FormatException &&
              error is! _IncompleteDownloadResumeRegistry
          ? _DownloadRegistryReadFailure.unavailable
          : _DownloadRegistryReadFailure.invalid;
      if (_canResume) {
        _report('download-resume-read', cause: error, stack: stack);
      }
      return {};
    }
  }

  Future<void> _mutatePending(
    void Function(Map<String, _PendingDownload> map) mutate, {
    bool Function()? isCurrent,
    bool Function(Map<String, _PendingDownload>)? shouldWrite,
  }) {
    final write = _writeChain.then((_) async {
      if (isCurrent != null && !isCurrent()) return;
      final current = await _pendingDownloads();
      if (isCurrent != null && !isCurrent()) return;
      if (_pendingReadFailure != null) {
        throw StateError('Download resume state unavailable');
      }
      if (shouldWrite?.call(current) == false) return;
      final map = Map<String, _PendingDownload>.of(current);
      mutate(map);
      final encoded = jsonEncode([
        for (final pending in map.values) pending.toJson(),
      ]);
      // One KV value stopped fitting at about ten requests on the real store.
      // FileStore publishes its replacement metadata only after every chunk
      // is durable, preserving the old registry if an intermediate write fails.
      await _owner._storage.storeFile(
        _pendingDownloadsFile,
        Uint8List.fromList(utf8.encode(encoded)),
      );
      _pendingCache = map;
      if (!_layoutMarked) {
        try {
          // Publish the layout only AFTER the file. This also retires the old
          // JSON value; cancellation must not resurrect it as a fallback.
          await _owner._storage.putSetting(_pendingDownloadsKey, _fileLayout);
          _layoutMarked = true;
        } catch (error, stack) {
          // The authoritative file is already committed. Retry marker cleanup
          // on the next mutation without misreporting that commit as lost.
          _report('download-resume-layout', cause: error, stack: stack);
        }
      }
      _emitResumeState();
    });
    _writeChain = write.then<void>((_) {}, onError: (_) {});
    return write;
  }

  void _emitResumeState() {
    if (_resumeChanges.isClosed) return;
    final next = {
      for (final id in _pendingCache?.keys ?? const <String>[])
        if (!_owner._cancelledDownloads.contains(id) && !_isComplete(id))
          id: isPaused(id)
              ? ContentResumeState.paused
              : ContentResumeState.retrying,
    };
    if (next.length == _lastResumeState.length &&
        next.entries.every((e) => _lastResumeState[e.key] == e.value)) {
      return;
    }
    _lastResumeState = Map.unmodifiable(next);
    _resumeChanges.add(_lastResumeState);
  }

  void _armCalendarRecheck() {
    if (!_canResume || !_parked.containsValue(_DownloadPauseCause.calendarAge)) {
      _calendarRecheck?.cancel();
      _calendarRecheck = null;
      return;
    }
    _calendarRecheck ??= Timer(_calendarRecheckInterval, () {
      _calendarRecheck = null;
      _recheckCalendarDeferred();
    });
  }

  void _recheckCalendarDeferred() {
    if (!_canResume) {
      _armCalendarRecheck();
      return;
    }
    final now = _owner._now();
    for (final id in _parked.keys.toList(growable: false)) {
      if (_parked[id] != _DownloadPauseCause.calendarAge) continue;
      final pending = _pendingCache?[id];
      if (pending == null) {
        _unpark(id);
      } else if (_retryAgePause(pending, now) == null) {
        _unpark(id);
        _schedule(id, earlierOnly: true);
      }
    }
    _armCalendarRecheck();
  }

  void _unpark(String contentId) {
    final cause = _parked.remove(contentId);
    if (cause == null) return;
    if (cause == _DownloadPauseCause.calendarAge) _armCalendarRecheck();
    _attempts.remove(contentId);
    _emitResumeState();
  }

  Future<void> record(
    String contentId, {
    required String mode,
    String? savedPath,
    String? destinationIdentity,
    required Iterable<NodeId> peers,
    required bool Function() isCurrent,
    required bool userInitiated,
  }) async {
    if (!isCurrent() ||
        _owner._disposed ||
        _owner._cancelledDownloads.contains(contentId)) {
      return;
    }
    final holders = [for (final peer in peers) NodeId(peer.bytes)];
    final boot = await _readBootClock();
    if (!isCurrent() ||
        _owner._disposed ||
        _owner._cancelledDownloads.contains(contentId)) {
      return;
    }
    await _mutatePending((map) {
      // Preparation can yield on storage/source discovery before recording.
      // Cancellation must win over that suspended attempt, including a write
      // already queued on the persistence chain. A fresh user tap clears the
      // cancellation latch before recording its new intent.
      if (_owner._cancelledDownloads.contains(contentId)) return;
      final prior = map[contentId];
      final now = _owner._now();
      final requested = prior?.requestedAt ?? now;
      final retryAt = userInitiated && prior != null
          ? now
          : prior?.lastRetryRequestedAt;
      map[contentId] = _PendingDownload(
        contentId: contentId,
        mode: mode,
        savedPath: savedPath ?? prior?.savedPath,
        destinationIdentity: savedPath == null
            ? prior?.destinationIdentity
            : destinationIdentity,
        peers: Set.unmodifiable({...?prior?.peers, ...holders}),
        requestedAt: requested,
        lastRetryRequestedAt: retryAt,
        retryElapsedStamp: prior == null || userInitiated
            ? BootElapsedStamp.observe(
                boot,
                (retryAt ?? requested).millisecondsSinceEpoch,
              )
            : prior.retryElapsedStamp,
      );
    }, isCurrent: isCurrent);
    if (!isCurrent()) return;
    if (userInitiated && _pausedForAge(contentId)) {
      _unpark(contentId);
    }
    final manifest = _owner._offered[contentId]?.values.firstOrNull;
    if (manifest != null) {
      unawaited(persistManifestIfPending(manifest));
    }
  }

  void pullStarted(String contentId) =>
      _activePullCount[contentId] = (_activePullCount[contentId] ?? 0) + 1;

  void pullEnded(String contentId) {
    final count = (_activePullCount[contentId] ?? 1) - 1;
    if (count <= 0) {
      _activePullCount.remove(contentId);
    } else {
      _activePullCount[contentId] = count;
    }
  }

  bool pullActive(String contentId) =>
      (_activePullCount[contentId] ?? 0) > 0 ||
      _owner._contentFetching.contains(contentId) ||
      _owner._contentAvailability.hasPending(contentId);

  Object noteAutomaticOffer(String contentId, {required bool newPost}) {
    if (newPost) return _automaticOffers[contentId] = Object();
    return _automaticOffers.putIfAbsent(contentId, Object.new);
  }

  bool ownsAutomaticOffer(String contentId, Object? offer) =>
      offer != null && identical(_automaticOffers[contentId], offer);

  void forgetAutomaticOffer(String contentId) {
    _automaticOffers.remove(contentId);
  }

  Future<void> retireAutomaticAfterDeletion(String contentId) async {
    final offer = _automaticOffers[contentId];
    bool canRetire() =>
        _canResume &&
        ownsAutomaticOffer(contentId, offer) &&
        !_preparations.containsKey(contentId) &&
        !_inFlight.containsKey(contentId) &&
        _pendingCache?.containsKey(contentId) != true &&
        !_owner._fetchSavePath.containsKey(contentId) &&
        !_owner._contentAvailability.hasPending(contentId) &&
        _owner._contentFetching.active(contentId)?.sink == null;
    if (!canRetire()) return;
    await _pendingDownloads();
    if (!canRetire() || _pendingReadFailure != null) return;
    final references = await _owner._storage.sharedContentReferenceSnapshot();
    if (!references.complete ||
        references.referencedContentIds.contains(contentId) ||
        !canRetire()) {
      return;
    }
    // Drop the current work instead of setting the user-cancel latch. A
    // future post can legitimately offer the same content again.
    _owner._contentAvailability.forgetOffer(contentId);
    _clearRetryState(contentId);
    _owner._contentFetching.take(contentId);
    _owner._contentStreams.runPull(
      () => _owner._contentStreams.abortPulls(contentId),
    );
  }

  void noteDatagramFailure(String contentId, NodeId peer) {
    if (_pendingCache?.containsKey(contentId) != true) return;
    final failed = _datagramFailureOrder.putIfAbsent(contentId, () => {});
    failed.remove(peer);
    failed.add(peer);
  }

  List<NodeId> orderDatagramSources(String contentId, List<NodeId> peers) {
    final failed = _datagramFailureOrder[contentId];
    if (failed == null) return peers;
    return [
      for (final peer in peers)
        if (!failed.contains(peer)) peer,
      // When all holders have failed, retry the least recent one first.
      for (final peer in failed)
        if (peers.contains(peer)) peer,
    ];
  }

  Future<void> persistManifestIfPending(ContentManifest manifest) async {
    final cid = manifest.contentId;
    if (_owner._disposed || _persistedManifests.containsKey(cid)) return;
    final attempt = Object();
    _persistedManifests[cid] = attempt;
    var persisted = false;
    try {
      if (!(await _pendingDownloads()).containsKey(cid) ||
          _owner._disposed ||
          !identical(_persistedManifests[cid], attempt)) {
        return;
      }
      await _owner._writeServeManifest(manifest);
      persisted = true;
    } catch (error, stack) {
      _report('download-resume-manifest-write', cause: error, stack: stack);
    } finally {
      if (!persisted && identical(_persistedManifests[cid], attempt)) {
        _persistedManifests.remove(cid);
      }
    }
  }

  Future<ContentManifest?> loadPersistedManifest(String contentId) async {
    try {
      final bytes = await _resumeProbe((
        'manifest-bytes',
        contentId,
      ), () => _owner._storage.loadFile('mf:$contentId'));
      if (bytes == null) return null;
      final manifest = ContentManifest.fromJson(
        jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
      );
      if (manifest == null || manifest.contentId != contentId) return null;
      return manifest;
    } on TimeoutException {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  Future<_PendingFileVerification?> verificationFor(
    String contentId,
    bool Function() isCurrent,
  ) async {
    final manifest = await loadPersistedManifest(contentId);
    if (!isCurrent()) return null;
    if (manifest != null) {
      return (manifest: manifest, name: manifest.name, size: manifest.size);
    }

    // The full manifest is optional during receipt. A durable offer can
    // supply the original name and length even after a failed manifest write.
    // These are only hints: the reconstructed content ID must still match.
    final intent = (await _pendingDownloads())[contentId];
    if (intent == null || !isCurrent()) return null;
    return _storedOfferVerification(intent, isCurrent);
  }

  Future<_PendingFileVerification?> _storedOfferVerification(
    _PendingDownload intent,
    bool Function() isCurrent,
  ) async {
    final contentId = intent.contentId;
    for (final peer in intent.peers) {
      final messages = await _resumeProbe((
        'offer-history',
        peer.hex,
      ), () => _owner._storage.loadMessages(peer.hex));
      if (!isCurrent()) return null;
      for (final message in messages) {
        if (message.fileContentId != contentId && message.fileId != contentId) {
          continue;
        }
        final name = message.fileName;
        final size = message.fileSize;
        if (name != null && name.isNotEmpty && size != null && size >= 0) {
          return (manifest: null, name: name, size: size);
        }
      }
    }
    return null;
  }

  bool _isComplete(String contentId) {
    final completion = _completions[contentId];
    return completion != null &&
        identical(_pendingCache?[contentId], completion.intent);
  }

  void received(String contentId, String? savedToPath) {
    diagnosticJournal.record(DiagnosticEvent.downloadReceived);
    final intent = _pendingCache?[contentId];
    if (intent == null) return;
    final path = intent.externalPath;
    if (path == savedToPath) {
      complete(contentId);
    } else if (path != null && savedToPath == null) {
      // The container copy can satisfy the still-outstanding external save.
      _unpark(contentId);
      _schedule(contentId);
    }
  }

  void complete(String contentId) {
    final intent = _pendingCache?[contentId];
    if (intent == null || _isComplete(contentId) || _owner._disposed) return;
    _completions.remove(contentId)?.retry?.cancel();
    final completion = _DownloadCompletion(intent);
    _completions[contentId] = completion;
    _clearRetryState(contentId);
    _emitResumeState();
    unawaited(_persistCompletion(contentId, completion));
  }

  /// Defer retirement of an external save until its original handle closes.
  /// The callback owns only the intent that existed when the last source left.
  void Function()? verifyAfterSourceLoss(String contentId) {
    final intent = _pendingCache?[contentId];
    if (intent?.externalPath == null) return null;
    return () {
      if (!identical(_pendingCache?[contentId], intent)) return;
      _unpark(contentId);
      _schedule(contentId, earlierOnly: true);
    };
  }

  bool hasExternalSave(String contentId) =>
      _pendingCache?[contentId]?.externalPath != null &&
      !_owner._cancelledDownloads.contains(contentId) &&
      !_isComplete(contentId);

  Iterable<NodeId> externalSaveSources(String contentId) =>
      hasExternalSave(contentId) ? _pendingCache![contentId]!.peers : const [];

  bool rejectedStoredCopy(String contentId) =>
      _rejectedStoredCopies.contains(contentId);

  void noteRejectedStoredCopy(String contentId) {
    if (hasExternalSave(contentId)) _rejectedStoredCopies.add(contentId);
  }

  void finishUnavailable(String contentId) {
    complete(contentId);
    _owner._reportContentDownloadFailure(contentId);
  }

  Future<void> _persistCompletion(
    String contentId,
    _DownloadCompletion completion,
  ) async {
    bool isCurrent() =>
        identical(_completions[contentId], completion) &&
        identical(_pendingCache?[contentId], completion.intent);

    completion.retry = null;
    try {
      // A newer intent may reuse the same path. Match the old registry entry
      // inside the write chain before changing the queue.
      await _removePending(
        contentId,
        isCurrent: isCurrent,
        matches: (intent) => identical(intent, completion.intent),
      );
    } catch (error, stack) {
      if (!isCurrent()) return;
      _report('download-resume-write', cause: error, stack: stack);
      if (_canResume) {
        completion.retry = Timer(_retryDelay(++completion.attempts), () {
          unawaited(_persistCompletion(contentId, completion));
        });
      }
    } finally {
      if (identical(_completions[contentId], completion) &&
          completion.retry == null) {
        _completions.remove(contentId);
      }
    }
  }

  /// Own the local completion once the transport has saved all verified
  /// pieces. A retry needs the original offer and receipt, but no stream.
  Future<void> finalizeStored(
    String contentId,
    Future<void> Function(bool Function()) finish,
  ) async {
    if (_storedFinalizations.containsKey(contentId)) return;
    final finalization = _StoredDownloadFinalization(finish);
    _storedFinalizations[contentId] = finalization;
    await _runStoredFinalization(contentId, finalization);
  }

  Future<void> _runStoredFinalization(
    String contentId,
    _StoredDownloadFinalization finalization,
  ) async {
    bool isCurrent() =>
        _canResume &&
        !_owner._cancelledDownloads.contains(contentId) &&
        identical(_storedFinalizations[contentId], finalization);

    finalization.retry = null;
    try {
      if (isCurrent()) await finalization.finish(isCurrent);
    } catch (error, stack) {
      if (!isCurrent()) return;
      _report('download-stored-finalization', cause: error, stack: stack);
      finalization.retry = Timer(_retryDelay(++finalization.attempts), () {
        _owner._contentStreams.runPull(
          () => _runStoredFinalization(contentId, finalization),
        );
      });
    } finally {
      if (finalization.retry == null &&
          identical(_storedFinalizations[contentId], finalization)) {
        _storedFinalizations.remove(contentId);
      }
    }
  }

  void _clearRetryState(String contentId) {
    _timers.remove(contentId)?.timer.cancel();
    _storedFinalizations.remove(contentId)?.retry?.cancel();
    _retireStoredRepairOffer(contentId);
    _attempts.remove(contentId);
    _datagramFailureOrder.remove(contentId);
    _progressAt.remove(contentId);
    _sourceWakeDuringPull.remove(contentId);
    if (_parked.remove(contentId) == _DownloadPauseCause.calendarAge) {
      _armCalendarRecheck();
    }
    _rejectedStoredCopies.remove(contentId);
    _reportedAccessDenied.remove(contentId);
    _persistedManifests.remove(contentId);
  }

  // The UI can display bytes verified on disk and bytes read from the wire
  // before they are verified. Neither has advanced the saved download.
  void noteSavedProgress(String contentId) {
    if (!_canResume || _pendingCache?.containsKey(contentId) != true) return;
    _reportedAccessDenied.remove(contentId);
    _progressAt[contentId] = _owner._retryNow();
    _sourceWakeDuringPull.remove(contentId);
    _attempts.remove(contentId);
    _unpark(contentId);
  }

  void retryStoredRequest(String contentId) {
    if (_pendingCache?[contentId]?.mode == _PendingDownload.modeStore) {
      _schedule(contentId, earlierOnly: true);
    }
  }

  void resumePausedRequest(String contentId) {
    if (!_canResume ||
        !isPaused(contentId) ||
        _pendingCache?.containsKey(contentId) != true ||
        _isComplete(contentId) ||
        _owner._cancelledDownloads.contains(contentId)) {
      return;
    }
    if (_pausedForAge(contentId)) {
      unawaited(_resumeAgeDeferred(contentId));
      return;
    }
    _reportedAccessDenied.remove(contentId);
    _unpark(contentId);
    _schedule(contentId, earlierOnly: true);
  }

  Future<void> _resumeAgeDeferred(String contentId) async {
    final previous = _pendingCache?[contentId];
    if (previous == null) return;
    final boot = await _readBootClock();
    if (!_canResume || !identical(_pendingCache?[contentId], previous)) return;
    final refreshed = previous.withRetryRequestedAt(_owner._now(), boot);
    try {
      await _mutatePending(
        (map) => map[contentId] = refreshed,
        shouldWrite: (map) => identical(map[contentId], previous) &&
            _pausedForAge(contentId),
        isCurrent: () => _canResume &&
            !_owner._cancelledDownloads.contains(contentId) &&
            !_isComplete(contentId),
      );
      if (!_canResume ||
          _owner._cancelledDownloads.contains(contentId) ||
          !identical(_pendingCache?[contentId], refreshed)) {
        return;
      }
      _unpark(contentId);
      _schedule(contentId, earlierOnly: true);
    } catch (error, stack) {
      if (_canResume) {
        _report('download-resume-calendar', cause: error, stack: stack);
      }
    }
  }

  Future<void> _removePending(
    String contentId, {
    bool Function()? isCurrent,
    required bool Function(_PendingDownload) matches,
  }) {
    // Decide after earlier queued writes. This orders cancellation after an
    // in-flight insertion and checks completion against the latest target.
    return _mutatePending(
      (map) => map.remove(contentId),
      isCurrent: isCurrent,
      shouldWrite: (current) {
        final intent = current[contentId];
        if (intent == null || !matches(intent)) return false;
        _clearRetryState(contentId);
        return true;
      },
    );
  }

  Future<void> start() async {
    _failedSub ??= _owner._contentFailed.stream.listen((failure) async {
      if (!_canResume) return;
      final (:contentId, :sourceFailure) = failure;
      diagnosticJournal.record(DiagnosticEvent.downloadFailed);
      if ((await _pendingDownloads()).containsKey(contentId)) {
        final sourceRestored = _takeRecentSourceWake(contentId);
        _schedule(
          contentId,
          backoff: true,
          sourceFailure: sourceFailure,
          sourceRestored: sourceFailure && sourceRestored,
        );
      }
    });
    await resumeAll(initial: startDelay, stagger: const Duration(seconds: 2));
  }

  Future<void> resumeAll({
    Duration initial = const Duration(seconds: 2),
    Duration stagger = Duration.zero,
  }) async {
    if (!_canResume) return;
    final pending = await _pendingDownloads();
    if (!_canResume) return;
    if (_pendingReadFailure == _DownloadRegistryReadFailure.unavailable) {
      _pendingReadRetry ??= Timer(_retryDelay(++_pendingReadAttempts), () {
        _pendingReadRetry = null;
        unawaited(resumeAll(initial: initial, stagger: stagger));
      });
      return;
    }
    _stopPendingReadRetry();
    _recheckCalendarDeferred();
    final warmed = <String>{};
    for (final entry in pending.entries) {
      if (isPaused(entry.key) || _isComplete(entry.key)) continue;
      for (final peer in entry.value.peers) {
        final target = _owner._contentAvailability.streamTargetFor(
          peer,
          entry.key,
        );
        // One identity may have offered different files from different devices.
        if (warmed.add(target.hex)) warmPeer(target);
      }
    }
    var index = 0;
    for (final contentId in pending.keys.toList(growable: false)) {
      // Reconnecting our own node does not establish a route to the holder.
      // Keep paused downloads idle until fresh evidence for that holder.
      if (isPaused(contentId)) continue;
      _schedule(
        contentId,
        after: initial + stagger * index++,
        earlierOnly: true,
      );
    }
  }

  void reconcileOnConnect() {
    _attempts.clear();
    unawaited(resumeAll(stagger: const Duration(seconds: 2)));
  }

  void onOverlayRestored() {
    if (!_canResume) return;
    if (_pendingReadFailure == _DownloadRegistryReadFailure.unavailable) {
      unawaited(resumeAll(stagger: const Duration(seconds: 2)));
      return;
    }
    var delay = const Duration(seconds: 2);
    for (final contentId in _pendingCache?.keys ?? const <String>[]) {
      // Local connectivity only justifies advancing a pending attempt.
      // Paused downloads still need evidence from a holder.
      if (isPaused(contentId) || !_hasSourceRetryOrActiveAttempt(contentId)) {
        continue;
      }
      _wakeDownloadForSource(contentId, delay, fromHolder: false);
      delay += const Duration(seconds: 2);
    }
  }

  void warmPeer(NodeId peer, {String? contentId}) {
    final transport = _owner._transport;
    if (transport is! StreamTransport) return;
    final target = contentId == null
        ? peer
        : _owner._contentAvailability.streamTargetFor(peer, contentId);
    unawaited(
      (transport as StreamTransport).warmStreamPeer(target).catchError((
        Object e,
      ) {
        devLog(() => 'xVeil[stream]: warm ${peer.short} failed: $e');
      }),
    );
  }

  bool isPaused(String contentId) => _parked.containsKey(contentId);

  bool isPausedForLocalReason(String contentId) =>
      _parked[contentId] == _DownloadPauseCause.localFailure ||
      _pausedForAge(contentId);

  bool _park(
    String contentId, {
    _DownloadPauseCause cause = _DownloadPauseCause.sourceUnavailable,
  }) {
    _timers.remove(contentId)?.timer.cancel();
    _sourceWakeDuringPull.remove(contentId);
    if (isPaused(contentId)) return false;
    _parked[contentId] = cause;
    _emitResumeState();
    return true;
  }

  void pauseWithoutSources(String contentId, int candidates) {
    if (!_canResume ||
        _owner._cancelledDownloads.contains(contentId) ||
        _pendingCache?.containsKey(contentId) != true) {
      return;
    }
    // Eligibility was checked across awaits. A holder can become available
    // before that check returns, with no second wake after we pause.
    if (_takeRecentSourceWake(contentId, holderOnly: true)) {
      _unpark(contentId);
      _schedule(
        contentId,
        after: const Duration(seconds: 2),
        sourceFailure: true,
        earlierOnly: true,
      );
      return;
    }
    if (!_park(contentId)) return;
    diagnosticJournal.record(
      DiagnosticEvent.downloadParked,
      values: {DiagnosticMetric.sources: candidates},
    );
    devLog(() => 'xVeil[content]: paused — no eligible download source');
  }

  Future<void> onOffer(
    String contentId, {
    required bool fresh,
    ContentManifest? manifest,
  }) async {
    if (_owner._disposed) return;
    if (!(await _pendingDownloads()).containsKey(contentId)) return;
    if (_isComplete(contentId)) return;
    if (manifest != null) {
      unawaited(persistManifestIfPending(manifest));
    }
    // A reply to our own reoffer has the same metadata and does not establish
    // a new file route. Keep the pause even if that reply arrived very late.
    if (fresh) {
      _wakeDownloadForSource(contentId, const Duration(seconds: 3));
      return;
    }
    if (isPaused(contentId)) return;
    if (_timers.containsKey(contentId)) return;
    _schedule(contentId, after: const Duration(seconds: 3));
  }

  /// Whether any recorded holder is still a source we may pull from.
  Future<bool> _anyEligibleSource(
    List<NodeId> peers,
    String contentId,
    bool Function() isCurrent,
  ) async {
    if (!isCurrent()) return false;
    final eligible = await _owner._eligiblePullSources(peers, contentId);
    return isCurrent() && eligible.isNotEmpty;
  }

  void noteHolderReachable(
    NodeId peer, {
    NodeId? device,
    bool advanceRetry = false,
  }) {
    if (!_canResume ||
        (_parked.isEmpty &&
            (!advanceRetry || _pendingCache?.isNotEmpty != true))) {
      return;
    }
    unawaited(
      _wakeHolder(peer, device, advanceRetry: advanceRetry).catchError((
        Object error,
      ) {
        devLog(
          () => 'xVeil[content]: holder wake deferred (${error.runtimeType})',
        );
      }),
    );
  }

  Future<void> _wakeHolder(
    NodeId peer,
    NodeId? device, {
    required bool advanceRetry,
  }) async {
    // A looped-back self-addressed frame cannot make a holder reachable.
    if (peer.hex == await _owner._selfHex() || !_canResume) return;
    final pending = await _pendingDownloads();
    if (!_canResume) return;
    final candidates = advanceRetry
        ? pending.keys
        : _parked.keys.toList(growable: false);
    for (final contentId in candidates) {
      final intent = pending[contentId];
      if (intent == null) {
        _parked.remove(contentId);
        continue;
      }
      if (!isPaused(contentId) && !_hasSourceRetryOrActiveAttempt(contentId)) {
        continue;
      }
      final matching = intent.peers.any(
        (holder) => _owner._contentAvailability.matchesHolderRoute(
          contentId,
          holder,
          peer,
          device,
        ),
      );
      if (!matching) continue;
      _wakeDownloadForSource(contentId, const Duration(seconds: 2));
    }
  }

  bool _hasSourceRetryOrActiveAttempt(String contentId) =>
      _timers[contentId]?.sourceFailure == true ||
      _downloadAttemptActive(contentId);

  bool _downloadAttemptActive(String contentId) =>
      _preparations.containsKey(contentId) ||
      _inFlight.containsKey(contentId) ||
      pullActive(contentId);

  bool _takeRecentSourceWake(String contentId, {bool holderOnly = false}) {
    final wake = _sourceWakeDuringPull.remove(contentId);
    final at = holderOnly ? wake?.holder : wake?.latest;
    return at != null &&
        _owner._retryNow().difference(at) <= _owner._streamRequestTimeout;
  }

  void _wakeDownloadForSource(
    String contentId,
    Duration delay, {
    bool fromHolder = true,
  }) {
    if (!_canResume ||
        _owner._cancelledDownloads.contains(contentId) ||
        isPausedForLocalReason(contentId)) {
      return;
    }
    final sourceRetry = _timers[contentId]?.sourceFailure == true;
    if (!isPaused(contentId) &&
        !sourceRetry &&
        _downloadAttemptActive(contentId)) {
      // The active attempt may be bound to the old route. Preserve the hint
      // for its failure handler without opening a second stream.
      final now = _owner._retryNow();
      _sourceWakeDuringPull[contentId] = (
        latest: now,
        holder: fromHolder ? now : _sourceWakeDuringPull[contentId]?.holder,
      );
      return;
    }
    _unpark(contentId);
    _schedule(
      contentId,
      after: delay,
      sourceFailure: sourceRetry,
      earlierOnly: true,
    );
  }

  Duration _retryDelay(int attempt) {
    final candidate = backoffBase * (1 << (attempt - 1).clamp(0, 6));
    return candidate > backoffCap ? backoffCap : candidate;
  }

  void _stopPendingReadRetry() {
    _pendingReadRetry?.cancel();
    _pendingReadRetry = null;
    _pendingReadAttempts = 0;
  }

  void _schedule(
    String contentId, {
    Duration? after,
    bool backoff = false,
    bool sourceFailure = false,
    bool sourceRestored = false,
    bool earlierOnly = false,
  }) {
    if (!_canResume ||
        _owner._cancelledDownloads.contains(contentId) ||
        _isComplete(contentId) ||
        _pausedForAge(contentId)) {
      return;
    }
    var delay = after ?? Duration.zero;
    if (backoff) {
      if (isPaused(contentId)) return;
      final attempt = (_attempts[contentId] ?? 0) + 1;
      _attempts[contentId] = attempt;
      // The failed pull may have been running on the old route. A fresh
      // wake warrants one attempt even when the offline budget is exhausted.
      if (attempt >= _resumeParkAfterAttempts && !sourceRestored) {
        _park(
          contentId,
          cause: sourceFailure
              ? _DownloadPauseCause.sourceUnavailable
              : _DownloadPauseCause.localFailure,
        );
        diagnosticJournal.record(
          DiagnosticEvent.downloadParked,
          values: {DiagnosticMetric.attempt: attempt},
        );
        devLog(
          () =>
              'xVeil[content]: auto-resume PARKED '
              '${contentId.substring(0, 12)} after $attempt fruitless attempts — '
              '${sourceFailure ? 'waiting for a holder' : 'local failure'}',
        );
        return;
      }
      final bounded = _retryDelay(attempt);
      const restoredDelay = Duration(seconds: 2);
      delay = sourceRestored && restoredDelay < bounded
          ? restoredDelay
          : bounded;
    }
    final dueAt = _owner._retryNow().add(delay);
    final previous = _timers[contentId];
    if (earlierOnly && previous != null && !dueAt.isBefore(previous.dueAt)) {
      return;
    }
    previous?.timer.cancel();
    final timer = Timer(delay, () {
      _timers.remove(contentId);
      if (_inFlight.containsKey(contentId)) {
        _schedule(
          contentId,
          after: const Duration(seconds: 30),
          sourceFailure: sourceFailure,
        );
      } else {
        unawaited(_resume(contentId));
      }
    });
    _timers[contentId] = (
      timer: timer,
      dueAt: dueAt,
      sourceFailure: sourceFailure,
    );
  }

  /// How many resume ticks have actually run. Test seam: the difference
  /// between a download that parks once and one that is re-armed on every
  /// reconnect is invisible from the outside — a re-armed tick that parks
  /// again sends nothing and opens nothing. It is only visible here.
  int resumeTicks = 0;

  bool acceptStoredRepairOffer(NodeId peer, ContentManifest manifest) {
    final cid = manifest.contentId;
    final wait = _storedRepairOffers[cid];
    if (!_canResume ||
        _owner._cancelledDownloads.contains(cid) ||
        wait == null ||
        wait.result.isCompleted ||
        !_owner._realtimeControl._consentCurrent(peer, wait.contacts[peer])) {
      return false;
    }
    wait.result.complete((peer, manifest));
    return true;
  }

  void _retireStoredRepairOffer(String contentId) {
    final wait = _storedRepairOffers.remove(contentId);
    if (wait != null && !wait.result.isCompleted) wait.result.complete(null);
  }

  Future<(NodeId, ContentManifest)?> _requestStoredRepairOffer(
    String contentId,
    Iterable<NodeId> sources,
    bool Function() isCurrent,
  ) async {
    if (!isCurrent() || sources.isEmpty) return null;
    final wait = (
      contacts: {
        for (final peer in sources)
          peer: _owner._realtimeControl._consentEpoch(peer),
      },
      result: Completer<(NodeId, ContentManifest)?>(),
    );
    _storedRepairOffers[contentId] = wait;
    try {
      final response = wait.result.future.timeout(
        _owner._streamRequestTimeout,
        onTimeout: () => null,
      );
      final sent = Future.wait<bool>([
        for (final peer in sources)
          _owner._contentAvailability
              .requestContentReoffer(
                peer,
                contentId,
                isWanted: () => isCurrent() && !wait.result.isCompleted,
              )
              .catchError((Object error) {
                _owner._contentAvailability._reportReofferFailure(error);
                return false;
              }),
      ]);
      return await Future.any<(NodeId, ContentManifest)?>([
        response,
        sent.then<(NodeId, ContentManifest)?>(
          (results) => results.any((sent) => sent) ? response : null,
        ),
      ]);
    } finally {
      if (identical(_storedRepairOffers[contentId]?.result, wait.result)) {
        _retireStoredRepairOffer(contentId);
      }
    }
  }

  /// Complete a saved store request from disk. False means a checked repair
  /// has made the damaged pieces missing and a normal pull can resume them.
  Future<bool> _recoverStoredDownload(
    _PendingDownload intent,
    bool Function() isCurrent,
  ) async {
    final cid = intent.contentId;
    final storage = _owner._storage;
    void checkOwner() {
      if (!isCurrent()) throw const _DownloadPreparationRetired();
    }

    ContentManifest? manifest;
    FormatException? invalidManifest;
    try {
      manifest = await _resumeProbe((
        'stored-manifest',
        cid,
      ), () => storage.loadStoredContentManifest(cid, checkOwner: checkOwner));
    } on FormatException catch (error) {
      invalidManifest = error;
    }
    checkOwner();
    final writeManifest = manifest == null;
    var verifiedByReconstruction = false;
    manifest ??= _owner._offered[cid]?.values.firstOrNull;
    if (manifest == null) {
      final geometry = storage is StoredFileGeometryReader
          ? await _resumeProbe(
              ('geometry', cid),
              () =>
                  (storage as StoredFileGeometryReader).storedFileGeometry(cid),
            )
          : null;
      checkOwner();
      final offer = geometry == null
          ? await _storedOfferVerification(intent, isCurrent)
          : null;
      checkOwner();
      final name = geometry?.name ?? offer?.name;
      final size = geometry?.size ?? offer?.size;
      if (name == null || size == null) {
        if (invalidManifest != null) throw invalidManifest;
        // Older local blobs could have no manifest or stored name. Preserve
        // the cached bytes and retire their legacy request without an event.
        complete(cid);
        return true;
      }
      final pieceSize =
          geometry?.pieceSize ?? ContentManifest.adaptivePieceSize(size);
      if (!isSafeFileLabel(name) ||
          size < 0 ||
          pieceSize <= 0 ||
          pieceSize > ContentManifest.maxPieceBytes ||
          (size + pieceSize - 1) ~/ pieceSize > kMaxStoredFileBytes ~/ 64) {
        throw const FormatException('Stored download layout is invalid');
      }
      try {
        final reconstructed = await ContentManifest.fromReader(
          name: name,
          size: size,
          pieceSize: pieceSize,
          chunkBytes: pieceSize < ContentManifest.defaultChunkBytes
              ? pieceSize
              : ContentManifest.defaultChunkBytes,
          readRange: (offset, length) async {
            checkOwner();
            final bytes = await _resumeProbe((
              'stored-range',
              cid,
              offset,
              length,
            ), () => storage.readFileRange(cid, offset, length));
            checkOwner();
            if (bytes == null || bytes.length != length) {
              throw const _StoredDownloadSourceUnavailable(
                'Stored piece unreadable',
              );
            }
            return bytes;
          },
        );
        checkOwner();
        if (reconstructed.contentId == cid) {
          manifest = reconstructed;
          verifiedByReconstruction = true;
        }
      } on _StoredDownloadSourceUnavailable {
        // Without matching hashes, ask a holder before changing any bytes.
      }
    }

    if (manifest == null) {
      final candidates = await _owner._downloadSourceCandidates(
        cid,
        intent.peers,
      );
      checkOwner();
      final sources = await _owner._eligiblePullSources(candidates, cid);
      checkOwner();
      final head = await _owner._raceManifestHeaders(sources, cid);
      checkOwner();
      final discovered =
          head ?? await _requestStoredRepairOffer(cid, sources, isCurrent);
      checkOwner();
      if (discovered == null) {
        _schedule(cid, backoff: true, sourceFailure: true);
        return true;
      }
      manifest = discovered.$2;
      _owner._rememberOfferedManifest(discovered.$1, manifest);
    }

    if (!verifiedByReconstruction) {
      final size = await _resumeProbe((
        'stored-size',
        cid,
      ), () => storage.fileSize(cid));
      checkOwner();
      final damaged = <int>[];
      if (size == manifest.size) {
        for (var index = 0; index < manifest.pieceCount; index++) {
          final offset = index * manifest.pieceSize;
          final length = manifest.pieceLength(index);
          final bytes = await _resumeProbe((
            'stored-range',
            cid,
            offset,
            length,
          ), () => storage.readFileRange(cid, offset, length));
          checkOwner();
          if (bytes == null || !manifest.verifyPiece(index, bytes)) {
            damaged.add(index);
          }
        }
      }
      if (size != manifest.size || damaged.isNotEmpty) {
        if (storage is! StoredFileRepair) {
          throw StateError('Stored download is damaged');
        }
        if (writeManifest) {
          // Keep the new hashes across retries before unpublishing any pieces.
          await _owner._writeServeManifest(manifest);
          checkOwner();
        }
        final repair = await (storage as StoredFileRepair).prepareFileRepair(
          manifest,
          damaged,
        );
        checkOwner();
        if (repair == StoredFileRepairResult.incompatibleLayout) {
          throw StateError(
            'Stored download layout does not match its manifest',
          );
        }
        final present = await _resumeProbe((
          'has',
          cid,
        ), () => storage.hasFile(cid));
        checkOwner();
        if (!present) return false;
        _schedule(cid, backoff: true);
        return true;
      }
    }

    final size = await _resumeProbe((
      'stored-size',
      cid,
    ), () => storage.fileSize(cid));
    checkOwner();
    final present = await _resumeProbe((
      'has',
      cid,
    ), () => storage.hasFile(cid));
    checkOwner();
    if (size != manifest.size || !present) {
      throw StateError('Stored download changed during verification');
    }
    if (writeManifest) {
      await _owner._writeServeManifest(manifest);
      checkOwner();
    }
    // The existing message already identifies the attachment. Recovery of
    // local bytes does not create an offer or infer a receipt destination.
    _owner._publishContentReceived(
      cid,
      manifest.name,
      progressTotal: manifest.size,
    );
    _owner._signal();
    return true;
  }

  Future<void> _resume(String contentId) async {
    if (!_canResume ||
        _storedFinalizations.containsKey(contentId) ||
        _inFlight.containsKey(contentId) ||
        _isComplete(contentId)) {
      return;
    }
    resumeTicks++;
    final attempt = Object();
    _inFlight[contentId] = attempt;
    bool isCurrent() =>
        _canResume &&
        !_owner._cancelledDownloads.contains(contentId) &&
        !_isComplete(contentId) &&
        identical(_inFlight[contentId], attempt);
    final short = contentId.length >= 12
        ? contentId.substring(0, 12)
        : contentId;
    try {
      final intent = (await _pendingDownloads())[contentId];
      if (!isCurrent()) return;
      if (intent == null) {
        if (_pendingReadFailure == _DownloadRegistryReadFailure.unavailable) {
          _schedule(contentId, backoff: true);
        }
        return;
      }
      final path = intent.externalPath;
      var hasStoredCopy = path == null
          ? await _resumeProbe((
              'has',
              contentId,
            ), () => _owner._storage.hasFile(contentId))
          : await _resumeProbe((
              'local-copy',
              contentId,
            ), () => _owner._hasLocalDownloadCopy(contentId));
      if (!isCurrent()) return;
      if (path == null && hasStoredCopy) {
        // A live pull can publish the final piece before publishing the offer
        // and receipt. Presence alone must not retire its local completion.
        if (_storedFinalizations.containsKey(contentId)) return;
        if ((_activePullCount[contentId] ?? 0) > 0 ||
            _owner._contentFetching.contains(contentId)) {
          _schedule(contentId, after: liveGrace * 2);
          return;
        }
        if (await _recoverStoredDownload(intent, isCurrent) || !isCurrent()) {
          return;
        }
        hasStoredCopy = false;
      }
      // Reopen an outstanding external save to verify its destination.
      final unavailable =
          !hasStoredCopy &&
          await _resumeProbe((
            'gone',
            contentId,
          ), () => _owner.isContentUnavailable(contentId));
      if (!isCurrent()) return;
      if (path == null && unavailable) {
        complete(contentId);
        return;
      }
      if (hasStoredCopy && path != null) {
        if (_owner._fetchSavePath.containsKey(contentId)) {
          _schedule(contentId, after: liveGrace * 2);
        } else {
          await _resumePlainFile(
            intent,
            intent.peers,
            isCurrent,
            preferStoredCopy: true,
          );
        }
        return;
      }
      if (pullActive(contentId)) {
        _schedule(contentId, after: liveGrace * 2);
        return;
      }
      final lastProgress = _progressAt[contentId];
      if (lastProgress != null &&
          _owner._retryNow().difference(lastProgress) < liveGrace) {
        _schedule(contentId, after: liveGrace * 2);
        return;
      }
      if (path != null && !await _checkPlainDestination(intent, isCurrent)) {
        return;
      }
      if (!isCurrent()) return;
      if (unavailable) {
        if (await _verifyCompletedDestination(intent, isCurrent) ||
            !isCurrent()) {
          return;
        }
        final stillUnavailable = await _owner.isContentUnavailable(contentId);
        if (!isCurrent()) return;
        if (stillUnavailable) {
          finishUnavailable(contentId);
          return;
        }
      }
      var peers = await _owner._downloadSourceCandidates(
        contentId,
        intent.peers,
        includeStored: false,
      );
      if (!isCurrent()) return;
      var eligible = await _anyEligibleSource(peers, contentId, isCurrent);
      if (!isCurrent()) return;
      if (!eligible) {
        // A legacy or empty registry entry can still have an offer in chat
        // history. A source may also have been mirrored while we were closed.
        final prior = peers;
        peers = await _resumeProbe((
          'sources',
          contentId,
          prior.map((p) => p.hex).join(','),
        ), () => _owner._downloadSourceCandidates(contentId, prior));
        if (!isCurrent()) return;
        eligible = await _anyEligibleSource(peers, contentId, isCurrent);
        if (!isCurrent()) return;
      }
      if (!eligible) {
        if (!await _verifyCompletedDestination(intent, isCurrent) &&
            isCurrent()) {
          pauseWithoutSources(contentId, peers.length);
        }
        return;
      }
      if (_owner._offered[contentId] == null && peers.isNotEmpty) {
        final manifest = await _resumeProbe((
          'manifest',
          contentId,
        ), () => loadPersistedManifest(contentId));
        if (!isCurrent()) return;
        if (manifest != null) {
          // A saved manifest identifies the bytes, and incoming offers
          // identify which candidates actually advertised those bytes.
          final holders = await _owner._storedContentSourcePeers(contentId);
          if (!isCurrent()) return;
          for (final peer in peers) {
            if (holders.contains(peer) &&
                _owner._offered[contentId]?[peer] == null) {
              _owner._contentAvailability.rememberManifest(peer, manifest);
            }
          }
        } else if (await _verifyCompletedDestination(intent, isCurrent) ||
            !isCurrent()) {
          return;
        }
      }
      devLog(
        () =>
            'xVeil[content]: auto-resume $short '
            '(mode=${intent.mode}, attempt=${_attempts[contentId] ?? 0},'
            ' peers=${peers.length}, manifest=${_owner._offered[contentId] != null})',
      );
      diagnosticJournal.record(
        DiagnosticEvent.downloadRetry,
        values: {
          DiagnosticMetric.attempt: _attempts[contentId] ?? 0,
          DiagnosticMetric.sources: peers.length,
        },
      );
      if ((_attempts[contentId] ?? 0) >= 1) {
        for (final peer in peers) {
          unawaited(
            _owner
                .requestContentReoffer(peer, contentId)
                .then<void>(
                  (_) {},
                  onError: _owner._contentAvailability._reportReofferFailure,
                ),
          );
        }
      }
      if (path != null) {
        await _resumePlainFile(intent, peers, isCurrent);
      } else {
        // A resumed request can use the accepted holder's datagram route
        // after stream attempts fail, even before storing the first piece.
        await _owner._downloadContentFromAny(
          peers,
          contentId,
          userInitiated: false,
          allowDatagramsAfterStreamFailure: true,
        );
      }
    } catch (error, stack) {
      // A late failure belongs to the retired attempt, not the replacement.
      if (!isCurrent()) return;
      final destination = _pendingCache?[contentId]?.externalPath;
      if (destination != null &&
          error is FileSystemException &&
          reportDestinationWriteDenied(contentId, error, path: destination)) {
        _schedule(contentId, backoff: true);
        return;
      }
      if (kDiagnosticReportEnabled) {
        errorJournal.record(
          kind: 'download-resume',
          error: error,
          stack: stack,
          atMs: DateTime.now().millisecondsSinceEpoch,
        );
      }
      devLog(() => 'xVeil[content]: auto-resume $short failed: $error');
      _schedule(contentId, backoff: true);
    } finally {
      if (identical(_inFlight[contentId], attempt)) _inFlight.remove(contentId);
    }
  }

  Future<bool> _checkPlainDestination(
    _PendingDownload intent,
    bool Function() isCurrent,
  ) async {
    final contentId = intent.contentId;
    final path = intent.savedPath!;
    final expected = intent.destinationIdentity;
    if (_testPlainFileSinkOpener != null ||
        (expected != null &&
            await _resumeProbe(
                  ('destination', contentId, path, expected),
                  () => inspectPlainDownloadDestination(
                    path,
                    reportFailure: true,
                  ),
                ) ==
                expected)) {
      return true;
    }
    await _removePending(
      contentId,
      matches: (current) => isCurrent() && identical(current, intent),
    );
    if (isCurrent()) {
      _destinationNeedsSelection.add(contentId);
      if (!_owner._contentCancelled.isClosed) {
        _owner._contentCancelled.add(contentId);
      }
      _owner._signal();
    }
    return false;
  }

  Future<bool> _verifyCompletedDestination(
    _PendingDownload intent,
    bool Function() isCurrent,
  ) async {
    if (intent.externalPath == null) return false;
    final verification = await verificationFor(intent.contentId, isCurrent);
    if (verification == null || !isCurrent()) return false;
    return await _resumePlainFile(
          intent,
          const [],
          isCurrent,
          verifyOnly: verification,
        ) !=
        null;
  }

  Future<ContentDownloadResult?> _resumePlainFile(
    _PendingDownload intent,
    Iterable<NodeId> peers,
    bool Function() isCurrent, {
    bool preferStoredCopy = false,
    _PendingFileVerification? verifyOnly,
  }) async {
    if (!await _checkPlainDestination(intent, isCurrent) || !isCurrent()) {
      return ContentDownloadResult.noOffer;
    }
    final contentId = intent.contentId;
    final path = intent.savedPath!;
    final testOpener = _testPlainFileSinkOpener;
    final expected = intent.destinationIdentity;
    final opened = testOpener == null
        ? await veilPlainFileResumeOpener(path, expectedIdentity: expected)
        : null;
    final sink = testOpener == null
        ? opened?.sink
        : await testOpener(path, resume: true);
    if (!isCurrent()) {
      // Openers cannot be cancelled. Retain ownership of their late handle,
      // but never give an obsolete destination back to the download engine.
      await sink?.close();
      return ContentDownloadResult.noOffer;
    }
    if (sink == null) {
      if (!await _checkPlainDestination(intent, isCurrent) || !isCurrent()) {
        return ContentDownloadResult.noOffer;
      }
      // A vanished mount or temporarily unavailable save-panel grant is not
      // completion or cancellation. Keep the durable destination and verified
      // bytes; the caller applies the same bounded retry/parking policy as for
      // an opener that throws. A new user-selected path can replace this intent.
      throw StateError('Download destination unavailable');
    }
    return _owner._downloadContentToFileFromAny(
      peers,
      contentId,
      path,
      sink,
      userInitiated: false,
      preferStoredCopy: preferStoredCopy,
      flush: opened?.flush,
      destinationIdentity: expected,
      writeFailure: opened?.writeFailure,
      verifyOnly: verifyOnly,
    );
  }

  Future<void> dispose() async {
    _resumeReads.close();
    _automaticOffers.clear();
    _stopPendingReadRetry();
    _calendarRecheck?.cancel();
    _calendarRecheck = null;
    for (final cancellation in _cancellations.values) {
      cancellation.retry?.cancel();
    }
    _cancellations.clear();
    for (final finalization in _storedFinalizations.values) {
      finalization.retry?.cancel();
    }
    _storedFinalizations.clear();
    for (final cid in _storedRepairOffers.keys.toList(growable: false)) {
      _retireStoredRepairOffer(cid);
    }
    for (final completion in _completions.values) {
      completion.retry?.cancel();
      completion.retry = null;
    }
    _inFlight.clear();
    _preparations.clear();
    _rejectedStoredCopies.clear();
    for (final scheduled in _timers.values) {
      scheduled.timer.cancel();
    }
    _timers.clear();
    _sourceWakeDuringPull.clear();
    await _failedSub?.cancel();
    _failedSub = null;
    // Let completion writes already queued before shutdown retire their exact
    // entries. Failed writes cannot schedule another retry after disposal.
    await _writeChain;
    _completions.clear();
    unawaited(_resumeChanges.close());
    unawaited(_destinationNeedsSelection.close());
    unawaited(_destinationAccessDenied.close());
  }
}
