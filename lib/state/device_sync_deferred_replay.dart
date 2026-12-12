import 'dart:async';

import '../domain/device_sync.dart';

/// Only state projections owned by the local apply gate. Commands, ownership
/// documents and the separate message/cloud bridges keep their own paths.
bool replaysClockDeferredDeviceState(DeviceSyncKind kind) => switch (kind) {
  DeviceSyncKind.contactUp ||
  DeviceSyncKind.settingSet ||
  DeviceSyncKind.callLog ||
  DeviceSyncKind.readMark ||
  DeviceSyncKind.readPosition ||
  DeviceSyncKind.groupReadPosition ||
  DeviceSyncKind.groupPref ||
  DeviceSyncKind.groupNotify ||
  DeviceSyncKind.msgPin ||
  DeviceSyncKind.stickerPack => true,
  _ => false,
};

/// One elapsed-time timer for clock-deferred journal state. Retains only a
/// timestamp, never an event body or an earlier admission decision.
class DeviceSyncDeferredReplay {
  DeviceSyncDeferredReplay({
    required Future<void> Function() reload,
    int Function()? nowMs,
    bool Function(DeviceSyncKind)? tracksKind,
    this.pollInterval = const Duration(seconds: 30),
    this.onError,
  }) : // Public named parameter with a private stored callback.
       // ignore: prefer_initializing_formals
       _reload = reload,
       _tracksKind = tracksKind ?? replaysClockDeferredDeviceState,
       _now = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final Future<void> Function() _reload;
  final int Function() _now;
  final bool Function(DeviceSyncKind) _tracksKind;
  final Duration pollInterval;
  final void Function(Object error)? onError;
  Timer? _timer;
  int? _earliest;
  bool _replayRequested = false;
  bool _running = false;
  bool _closed = false;

  void noteDeferred(DeviceSyncEvent event) =>
      noteTimestamp(event.kind, event.tsMs);

  /// Retry a transient journal apply failure on the elapsed cadence.
  void requestReplay() {
    if (_closed) return;
    _replayRequested = true;
    _arm();
  }

  void noteTimestamp(DeviceSyncKind kind, int timestamp) {
    if (_closed || !_tracksKind(kind)) return;
    final previous = _earliest;
    if (previous == null || timestamp < previous) {
      _earliest = timestamp;
    }
    _arm();
  }

  void _arm() {
    if (_closed ||
        _running ||
        _timer != null ||
        (_earliest == null && !_replayRequested)) {
      return;
    }
    _timer = Timer(pollInterval, () {
      _timer = null;
      unawaited(_tick());
    });
  }

  Future<void> _tick() async {
    final due = _earliest;
    if (_closed) return;
    // Wall time is still the authority for eligibility. The elapsed timer
    // merely ensures a corrected wall clock is noticed promptly.
    final clockDue =
        due != null && due <= _now() + kDeviceSyncClockSkew.inMilliseconds;
    final replayRequested = _replayRequested;
    if (!clockDue && !replayRequested) {
      _arm();
      return;
    }
    _running = true;
    if (clockDue) _earliest = null;
    _replayRequested = false;
    try {
      await _reload();
    } catch (error) {
      if (!_closed) {
        final pending = _earliest;
        if (clockDue && (pending == null || due < pending)) _earliest = due;
        _replayRequested |= replayRequested;
        onError?.call(error);
      }
    } finally {
      _running = false;
      _arm();
    }
  }

  void close() {
    _closed = true;
    _timer?.cancel();
    _timer = null;
    _earliest = null;
    _replayRequested = false;
  }
}
