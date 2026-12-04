/// Aggregate media liveness, independent of quality/adaptation callbacks.
/// A failed worker snapshot must not rebase the counter and turn an old
/// packet into a new receipt when the worker responds again.
class CallMediaReceiveActivity {
  CallMediaReceiveActivity({this.counter = 'rx_pkts'});

  final String counter;
  bool supported = false;
  int _packets = 0;
  DateTime? _lastRxAt;

  DateTime? get lastRxAt => _lastRxAt;

  DateTime? observe(Map<String, Object?> stats, DateTime sampledAt) {
    final stalled = stats['worker_stalled'];
    final packets = stats[counter];
    // Older engines omit the worker flag; a present failure is not telemetry.
    if ((stalled != null && stalled != 0) || packets is! int || packets < 0) {
      return null;
    }
    supported = true;
    if (packets > _packets) {
      _packets = packets;
      _lastRxAt = sampledAt;
    }
    return _lastRxAt;
  }

  /// A replacement engine starts its counter at zero, but it cannot revoke
  /// a receipt already observed in this call or create a newer one. A new
  /// call uses the default full reset.
  void reset({bool preserveLastRxAt = false}) {
    _packets = 0;
    supported = false;
    if (!preserveLastRxAt) _lastRxAt = null;
  }
}
