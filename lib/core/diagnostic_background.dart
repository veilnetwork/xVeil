import 'dart:async';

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
  bool _disposed = false;

  void enter() {
    if (_disposed || !journal.enabled) return;
    _active++;
    begin();
  }

  void leave() {
    if (_active > 0) _active--;
  }

  void sent(int bytes) => _add(bytes, 0);
  void received(int bytes) => _add(0, bytes);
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
        DiagnosticMetric.durationMs: _elapsed.elapsedMilliseconds,
        DiagnosticMetric.activeFileTransfers: _active,
      },
    );
    _background.request();
    _quiet = _tx + _rx == 0 ? _quiet + 1 : 0;
    _tx = _rx = 0;
    _elapsed.reset();
    if (_quiet >= 3 && _active == 0) {
      _timer?.cancel();
      _timer = null;
      _elapsed.stop();
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_tx + _rx > 0) _sample();
    _timer?.cancel();
    _timer = null;
    _background.dispose();
    _elapsed.stop();
  }
}
