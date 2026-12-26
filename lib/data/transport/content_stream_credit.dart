import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'veil_transport.dart';

/// Optional endpoint flow control for the content stream, not a transport or
/// relay priority. An old server clamps the marked offset to EOF and sends only
/// its manifest; the client can reopen with the unmarked legacy request.
abstract final class ContentStreamCredit {
  static const offsetFlag = 1 << 62;
  static const manifestFlag = 1 << 31;
  // Ordinary SDK writes use at most 2 KiB frames. This leaves headroom in
  // its 256-event receive queue for partial frames, header and manifest.
  static const windowBytes = 256 * 1024;
  static const ackBytes = 64 * 1024;
  // Anonymous native streams have a real receive window and bounded delivery
  // channel. Keep an application cap as well, particularly across many pulls.
  static const maxFlowControlledWindowBytes = 2 * 1024 * 1024;

  static bool requested(int offset) => offset & offsetFlag != 0;
  static int offset(int value) => value & ~offsetFlag;
}

class ContentStreamCreditTimeout extends TimeoutException {
  ContentStreamCreditTimeout(Duration duration)
    : super('content stream credit acknowledgement idle', duration);
}

/// Count the four-byte response prefix already read during negotiation. ACK
/// before the next 64 KiB read, so acknowledgements can travel while the
/// remaining window is still in flight. The sender keeps the stream open for
/// final credit until the known-length content consumer closes or aborts it.
class ContentStreamCreditReceiver implements ReliableStream {
  ContentStreamCreditReceiver(this._inner, {required this.ackTimeout});
  final ReliableStream _inner;
  final Duration ackTimeout;
  int _received = 4, _acknowledged = 0;
  Future<void>? _closing, _aborting;

  @override
  Future<Uint8List> read({int maxBytes = 65536}) async {
    if (maxBytes <= 0) throw ArgumentError.value(maxBytes, 'maxBytes');
    if (_received - _acknowledged == ContentStreamCredit.ackBytes) {
      await _ack();
    }
    final limit = ContentStreamCredit.ackBytes - (_received - _acknowledged);
    final bytes = await _inner.read(maxBytes: math.min(maxBytes, limit));
    if (bytes.length > math.min(maxBytes, limit)) {
      throw StateError('content stream exceeded requested read');
    }
    _received += bytes.length;
    return bytes;
  }

  Future<void> _ack() async {
    final consumed = _received;
    final ack = Uint8List(8)..buffer.asByteData().setUint64(0, consumed);
    await _inner.write(ack).timeout(ackTimeout);
    _acknowledged = consumed;
  }

  @override
  Future<void> write(Uint8List data) => _inner.write(data);
  @override
  Future<void> close() => _aborting ?? (_closing ??= _close());

  Future<void> _close() async {
    try {
      if (_received > _acknowledged) await _ack();
      await _inner.close();
    } catch (_) {
      await abort();
      rethrow;
    }
  }

  @override
  Future<void> abort() => _aborting ??= Future<void>.sync(_inner.abort);
}

/// Bound the entire response, including large manifests. Credit is earned by
/// actual reads, not local admission or a timer. The owner aborts a failed
/// write. A timeout waiting for final credit allows queued data to drain.
class ContentStreamCreditSender implements ProgressiveReliableStream {
  ContentStreamCreditSender(
    this._inner, {
    required this.ackTimeout,
    this.onCreditWaitCompleted,
    this.beforeWrite,
  }) : _windowLimit = _inner is NativeFlowControlledReliableStream
           ? ContentStreamCredit.maxFlowControlledWindowBytes
           : ContentStreamCredit.windowBytes;

  /// Revalidate the next slice after queueing and any receiver credit wait.
  final Future<void> Function()? beforeWrite;
  final ReliableStream _inner;
  final Duration ackTimeout;
  final int _windowLimit;
  final void Function(Duration elapsed)? onCreditWaitCompleted;
  int _window = ContentStreamCredit.windowBytes;
  int _confirmedSinceGrowth = 0;
  int _sent = 0, _confirmed = 0;
  Future<void> _writes = Future<void>.value();
  Future<void>? _closing, _aborting;

  Future<void> _waitForCredit({bool finishing = false}) async {
    final observer = onCreditWaitCompleted;
    if (observer == null) return _readCredit(finishing: finishing);
    final timer = Stopwatch()..start();
    try {
      await _readCredit(finishing: finishing);
    } finally {
      timer.stop();
      observer(timer.elapsed);
    }
  }

  Future<void> _readCredit({required bool finishing}) async {
    final ack = Uint8List(8);
    var got = 0;
    var expired = false;
    // One deadline for this bounded control frame, including partial reads.
    await Future<void>.sync(() async {
      while (got < ack.length) {
        final bytes = await _inner.read(maxBytes: ack.length - got);
        if (expired) return;
        if (bytes.isEmpty || bytes.length > ack.length - got) {
          throw StateError('content stream credit truncated');
        }
        ack.setAll(got, bytes);
        got += bytes.length;
      }
    }).timeout(
      ackTimeout,
      onTimeout: () {
        expired = true;
        throw ContentStreamCreditTimeout(ackTimeout);
      },
    );
    final consumed = ack.buffer.asByteData().getUint64(0);
    final next = _confirmed + ContentStreamCredit.ackBytes;
    if (consumed > _sent ||
        consumed <= _confirmed ||
        (consumed != next && !(finishing && consumed == _sent))) {
      throw StateError('invalid content stream credit');
    }
    final newlyConfirmed = consumed - _confirmed;
    _confirmed = consumed;
    if (!finishing && _window < _windowLimit) {
      _confirmedSinceGrowth += newlyConfirmed;
      // Only increase after one complete flight has been consumed. Native
      // congestion control still paces the bytes; no extra wire negotiation is
      // needed because the receiver keeps the same 64 KiB acknowledgements.
      if (_confirmedSinceGrowth >= _window) {
        _window = math.min(_window * 2, _windowLimit);
        _confirmedSinceGrowth = 0;
      }
    }
  }

  @override
  Future<void> write(Uint8List data) =>
      writeWithProgress(data, onProgress: (_) {});

  /// Notify the deadline owner when credit starts and when a valid credit
  /// allows the next native write. A failed credit wait ends the operation.
  @override
  Future<void> writeWithProgress(
    Uint8List data, {
    required void Function(int admittedBytes) onProgress,
    void Function(bool waitingForCredit)? onCreditWait,
  }) {
    if (_closing != null || _aborting != null) {
      return Future<void>.error(StateError('content stream already closed'));
    }
    return _writes = _writes.then(
      (_) => _write(data, onProgress, onCreditWait),
    );
  }

  Future<void> _write(
    Uint8List data,
    void Function(int) onProgress,
    void Function(bool)? onCreditWait,
  ) async {
    var offset = 0;
    while (offset < data.length) {
      if (_sent - _confirmed >= _window) {
        onCreditWait?.call(true);
        await _waitForCredit();
        onCreditWait?.call(false);
      }
      final check = beforeWrite;
      if (check != null) await check();
      if (_aborting != null) throw StateError('content stream aborted');
      final n = math.min(data.length - offset, _window - (_sent - _confirmed));
      final chunk = Uint8List.sublistView(data, offset, offset + n);
      final inner = _inner;
      final start = offset;
      if (inner is ProgressiveReliableStream) {
        await inner.writeWithProgress(
          chunk,
          onProgress: (bytes) {
            if (bytes > 0 && bytes <= n) onProgress(start + bytes);
          },
        );
      } else {
        await inner.write(chunk);
      }
      _sent += n;
      offset += n;
      onProgress(offset);
    }
  }

  @override
  Future<Uint8List> read({int maxBytes = 65536}) =>
      _inner.read(maxBytes: maxBytes);
  @override
  Future<void> close() => _aborting ?? (_closing ??= _close());

  Future<void> _close() async {
    ({ContentStreamCreditTimeout error, StackTrace stack})? finalTimeout;
    try {
      await _writes;
      try {
        while (_confirmed < _sent) {
          await _waitForCredit(finishing: true);
        }
      } on ContentStreamCreditTimeout catch (error, stack) {
        // All bytes are queued. A reset would discard the tail still in
        // flight. Close normally and report the missing credit to the caller.
        finalTimeout = (error: error, stack: stack);
      }
      await _inner.close();
    } catch (_) {
      await abort();
      rethrow;
    }
    if (finalTimeout != null) {
      Error.throwWithStackTrace(finalTimeout.error, finalTimeout.stack);
    }
  }

  @override
  Future<void> abort() => _aborting ??= Future<void>.sync(_inner.abort);
}
