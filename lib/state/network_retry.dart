import 'dart:async';

class NetworkRetry {
  Timer? _timer;
  int _seconds = 1;

  void reset() {
    _timer?.cancel();
    _timer = null;
    _seconds = 1;
  }

  void schedule(Future<void> Function() retry) {
    if (_timer != null) return;
    _timer = Timer(Duration(seconds: _seconds), () {
      _timer = null;
      unawaited(retry());
    });
    _seconds = (_seconds * 2).clamp(1, 30);
  }
}
