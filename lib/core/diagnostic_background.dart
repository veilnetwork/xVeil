import 'dart:async';
import 'dart:typed_data';

import 'diagnostic_journal.dart';

typedef DiagnosticBackgroundReader = Future<Map<Object?, Object?>?> Function();

// Installed by the Flutter entrypoint, never by the headless daemon. Keep
// file-transfer diagnostics usable in both runtimes without importing dart:ui.
DiagnosticBackgroundReader? diagnosticBackgroundReader;

/// Bounded, read-only probe. Ordinary builds never call the platform channel.
Future<void> sampleDiagnosticBackgroundState({
  DiagnosticJournal? journal,
  Future<Map<Object?, Object?>?> Function()? readState,
}) async {
  final target = journal ?? diagnosticJournal;
  if (!target.enabled) return;
  final reader = readState ?? diagnosticBackgroundReader;
  try {
    final state = await (reader?.call() ?? Future.value(null)).timeout(
      const Duration(seconds: 1),
    );
    target.recordBackgroundState(state);
  } catch (_) {
    // Neither plugin exception text nor method arguments leave the process.
    target.record(
      DiagnosticEvent.backgroundSnapshot,
      values: {DiagnosticMetric.success: 0},
    );
  }
}

/// Handover must never wait for diagnostics. Keep at most one native read and
/// one coalesced follow-up, even if the platform read outlives our timeout.
class DiagnosticBackgroundSampler {
  DiagnosticBackgroundSampler({DiagnosticJournal? journal, this.readState})
    : journal = journal ?? diagnosticJournal;

  final DiagnosticJournal journal;
  final Future<Map<Object?, Object?>?> Function()? readState;
  bool _busy = false;
  bool _pending = false;
  bool _disposed = false;

  void request() {
    if (_disposed || !journal.enabled) return;
    _pending = true;
    if (!_busy) unawaited(_drain());
  }

  Future<void> _drain() async {
    _busy = true;
    try {
      while (_pending && !_disposed) {
        _pending = false;
        final read = Future<Map<Object?, Object?>?>.sync(
          readState ?? diagnosticBackgroundReader ?? () async => null,
        );
        // Attach the error handler before a synchronous plugin failure can
        // reach the event loop. Do not release the slot on timeout alone.
        final settled = read.then<void>((_) {}, onError: (Object _) {});
        await sampleDiagnosticBackgroundState(
          journal: journal,
          readState: () => read,
        );
        await settled;
      }
    } finally {
      _busy = false;
    }
  }

  void dispose() {
    _disposed = true;
    _pending = false;
  }
}

enum FileTransferWork { sourceRead, transportWrite, destinationWrite }

/// The application stream kind, not a claim about the underlying route.
enum FileStreamKind { anonymous, session }

/// Aggregate stream payload, never content IDs or names. Sample for a short
/// tail after progress stops to distinguish a stalled transfer from suspend.
/// The elapsed clock includes delays between samples, not a nominal cadence.
class DiagnosticFileActivity {
  DiagnosticFileActivity({
    DiagnosticJournal? journal,
    this.interval = const Duration(seconds: 15),
  }) : journal = journal ?? diagnosticJournal {
    _background = DiagnosticBackgroundSampler(journal: this.journal);
  }
  final DiagnosticJournal journal;
  final Duration interval;
  late final DiagnosticBackgroundSampler _background;
  final _elapsed = Stopwatch();
  Timer? _timer;
  int _tx = 0, _rx = 0, _quiet = 0, _active = 0;
  int _txAnonymous = 0, _txSession = 0;
  int _readUs = 0, _readCalls = 0, _readBytes = 0;
  int _creditWaitUs = 0, _creditWaitCalls = 0;
  final _workUs = List<int>.filled(FileTransferWork.values.length, 0);
  bool _disposed = false;

  void enter() {
    if (_disposed || !journal.enabled) return;
    _active++;
    begin();
  }

  void leave() {
    if (_active > 0) _active--;
  }

  void sent(int bytes, {FileStreamKind? streamKind}) {
    if (_disposed || !journal.enabled || bytes <= 0) return;
    switch (streamKind) {
      case FileStreamKind.anonymous:
        _txAnonymous += bytes;
      case FileStreamKind.session:
        _txSession += bytes;
      case null:
        break;
    }
    _add(bytes, 0);
  }

  void received(int bytes) => _add(0, bytes);

  // No clock allocation or timing calls in an ordinary build. Parallel
  // streams can accumulate more work time than the interval's wall time.
  Stopwatch? startWork() =>
      !_disposed && journal.enabled ? (Stopwatch()..start()) : null;

  void finishWork(FileTransferWork work, Stopwatch? timer) {
    if (timer == null || _disposed || !journal.enabled) return;
    timer.stop();
    _workUs[work.index] += timer.elapsedMicroseconds;
    begin();
  }

  /// Measure completed transport reads, before piece verification or storage.
  /// Includes protocol headers, and failed reads have zero returned bytes.
  Future<Uint8List> measureTransportRead(Future<Uint8List> Function() read) {
    if (_disposed || !journal.enabled) return read();
    return _measureTransportRead(read);
  }

  Future<Uint8List> _measureTransportRead(
    Future<Uint8List> Function() read,
  ) async {
    final timer = Stopwatch()..start();
    var bytes = 0;
    try {
      final data = await read();
      bytes = data.length;
      return data;
    } finally {
      timer.stop();
      if (!_disposed) {
        _readUs += timer.elapsedMicroseconds;
        _readCalls++;
        _readBytes += bytes;
        begin();
      }
    }
  }

  void recordCreditWait(Duration elapsed) {
    if (_disposed || !journal.enabled) return;
    _creditWaitUs += elapsed.inMicroseconds;
    _creditWaitCalls++;
    begin();
  }

  void _add(int tx, int rx) {
    if (_disposed || !journal.enabled || tx + rx <= 0) return;
    _tx += tx;
    _rx += rx;
    begin();
  }

  void begin() {
    if (_disposed || !journal.enabled || _timer != null) return;
    _elapsed
      ..reset()
      ..start();
    _quiet = 0;
    _background.request();
    _timer = Timer.periodic(interval, (_) => _sample());
  }

  void _sample() {
    journal.record(
      DiagnosticEvent.fileTransferSample,
      values: {
        DiagnosticMetric.fileTxBytes: _tx,
        DiagnosticMetric.fileRxBytes: _rx,
        DiagnosticMetric.fileTxAnonymousBytes: _txAnonymous,
        DiagnosticMetric.fileTxSessionBytes: _txSession,
        DiagnosticMetric.fileSourceReadUs:
            _workUs[FileTransferWork.sourceRead.index],
        DiagnosticMetric.fileTransportWriteUs:
            _workUs[FileTransferWork.transportWrite.index],
        DiagnosticMetric.fileDestinationWriteUs:
            _workUs[FileTransferWork.destinationWrite.index],
        DiagnosticMetric.fileTransportReadUs: _readUs,
        DiagnosticMetric.fileTransportReadCalls: _readCalls,
        DiagnosticMetric.fileTransportReadBytes: _readBytes,
        DiagnosticMetric.fileCreditWaitUs: _creditWaitUs,
        DiagnosticMetric.fileCreditWaitCalls: _creditWaitCalls,
        DiagnosticMetric.durationMs: _elapsed.elapsedMilliseconds,
        DiagnosticMetric.activeFileTransfers: _active,
      },
    );
    _background.request();
    final hasWork = _hasCompletedWork;
    _quiet = _tx + _rx == 0 && !hasWork ? _quiet + 1 : 0;
    _tx = _rx = 0;
    _txAnonymous = _txSession = 0;
    _readUs = _readCalls = _readBytes = 0;
    _creditWaitUs = _creditWaitCalls = 0;
    _workUs.fillRange(0, _workUs.length, 0);
    _elapsed.reset();
    if (_quiet >= 3 && _active == 0) {
      _timer?.cancel();
      _timer = null;
      _elapsed.stop();
    }
  }

  bool get _hasCompletedWork =>
      _readCalls > 0 ||
      _creditWaitCalls > 0 ||
      _workUs.any((value) => value > 0);

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_tx + _rx > 0 || _hasCompletedWork) _sample();
    _timer?.cancel();
    _timer = null;
    _background.dispose();
    _elapsed.stop();
  }
}
