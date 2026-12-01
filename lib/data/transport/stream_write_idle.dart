import 'dart:async';
import 'dart:typed_data';

import 'content_stream_credit.dart';
import 'veil_transport.dart';

class StreamWriteIdleTimeout extends TimeoutException {
  StreamWriteIdleTimeout(
    super.message,
    super.duration, {
    required this.hadProgress,
  });

  final bool hadProgress;
}

/// Bound lack of admission progress, rather than the time to write a large
/// block through an intentionally slow source. The owner aborts on failure.
Future<void> writeStreamWithIdleTimeout(
  ReliableStream stream,
  Uint8List data, {
  required Duration idle,
  required String timeoutLabel,
}) {
  if (idle <= Duration.zero) throw ArgumentError.value(idle, 'idle');
  if (stream is! ProgressiveReliableStream) {
    return stream
        .write(data)
        .timeout(
          idle,
          onTimeout: () => throw StreamWriteIdleTimeout(
            timeoutLabel,
            idle,
            hadProgress: false,
          ),
        );
  }
  final done = Completer<void>();
  var admitted = 0;
  Timer? timer;
  void arm() {
    timer?.cancel();
    timer = Timer(idle, () {
      done.completeError(
        StreamWriteIdleTimeout(timeoutLabel, idle, hadProgress: admitted > 0),
      );
    });
  }

  void recordProgress(int bytes) {
    if (done.isCompleted || bytes <= admitted || bytes > data.length) return;
    admitted = bytes;
    arm();
  }

  arm();
  Future<void>.sync(() {
    if (stream is ContentStreamCreditSender) {
      return stream.writeWithProgress(
        data,
        onProgress: recordProgress,
        onCreditWait: (waiting) {
          // The credit reader owns its own deadline. A valid credit gives the
          // next native write a full idle interval.
          if (done.isCompleted) return;
          if (waiting) {
            timer?.cancel();
          } else {
            arm();
          }
        },
      );
    }
    return stream.writeWithProgress(data, onProgress: recordProgress);
  }).then(
    (_) {
      timer?.cancel();
      if (!done.isCompleted) done.complete();
    },
    onError: (Object error, StackTrace stack) {
      timer?.cancel();
      if (!done.isCompleted) done.completeError(error, stack);
    },
  );
  return done.future;
}
