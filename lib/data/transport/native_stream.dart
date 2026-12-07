import 'dart:async';

import '../../core/log.dart';

/// Retry registering one native event stream. Cancellation releases the
/// subscription and any pending retry independently of the other streams.
Stream<T> observeNativeStream<T>(
  Stream<T> Function() open, {
  Stream<void>? retirement,
  required void Function() onRegistrationFailure,
  void Function()? onRegistered,
  void Function()? onSourceClosed,
  void Function()? onUnexpectedSourceClosed,
}) => Stream.multi((output) {
  StreamSubscription<T>? inbound;
  late final StreamSubscription<void>? shutdown;
  Future<void>? stopping;
  Timer? retry;
  var stopped = false;
  var retrySeconds = 1;

  Future<void> cancel() {
    stopped = true;
    retry?.cancel();
    return stopping ??=
        Future.wait<void>([?shutdown?.cancel(), ?inbound?.cancel()]).then<void>(
          (_) {},
          onError: (Object error, StackTrace _) {
            devLog(
              () =>
                  'xVeil[transport]: stream cleanup failed (${error.runtimeType})',
            );
          },
        );
  }

  void finish({bool sourceEnded = false}) {
    if (stopped) return;
    // A paused consumer may defer its done event. Release the native stream
    // subscription now so endpoint shutdown can still finish.
    unawaited(cancel());
    onSourceClosed?.call();
    if (sourceEnded) onUnexpectedSourceClosed?.call();
    unawaited(output.close());
  }

  void register() {
    if (stopped) return;
    try {
      final subscription = open().listen(
        (message) {
          if (!stopped) output.addSync(message);
        },
        onError: (Object error, StackTrace stack) {
          if (!stopped) output.addErrorSync(error, stack);
        },
        onDone: () => finish(sourceEnded: true),
      );
      inbound = subscription;
      if (output.isPaused) subscription.pause();
    } catch (_) {
      onRegistrationFailure();
      retry = Timer(Duration(seconds: retrySeconds), register);
      retrySeconds = (retrySeconds * 2).clamp(1, 30);
      return;
    }
    if (!stopped) onRegistered?.call();
  }

  shutdown = retirement?.listen(null, onDone: () => finish());
  output.onCancel = cancel;
  output.onPause = () => inbound?.pause();
  output.onResume = () => inbound?.resume();
  register();
}, isBroadcast: true);
