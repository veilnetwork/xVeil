// Loopback media streaming (video epic): the player plugins (ExoPlayer /
// AVPlayer) can only consume a FILE or a URL, but our blobs live in the
// encrypted container and the privacy canon forbids spilling plaintext to
// disk. So playback rides a 127.0.0.1 HTTP server, with the Range support
// seeking requires.
//
// P0-5: it serves from a [RangeSource] rather than a resident buffer. It used
// to hold the entire decrypted item in RAM for the life of the player, so
// opening a multi-GB video cost a multi-GB allocation before the first frame —
// and the whole file was decrypted even when the viewer watched ten seconds
// and closed it. Now only the range a player actually asks for is decrypted,
// and only while it is in flight. Still nothing on disk: the source reads out
// of the container, it does not stage a copy.
//
// Scope: one active item at a time (the open player), a fresh random token
// path per serve (a co-resident local process cannot guess the URL), stopped
// the moment the player closes.

import 'dart:async';
import 'dart:io';
import 'dart:math';

import '../domain/range_source.dart';
import 'owned_playback.dart';
import 'package:flutter/foundation.dart';

/// A parsed `Range: bytes=a-b` header against a body of [total] bytes:
/// closed, half-open (`a-`) and suffix (`-n`) forms, clamped to the body.
/// Null = no/invalid range → serve the whole body with 200 (players treat a
/// malformed range as "no range"; an UNSATISFIABLE one returns 416 upstream).
({int start, int end})? parseRange(String? header, int total) {
  if (header == null || total <= 0) return null;
  final m = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(header.trim());
  if (m == null) return null;
  final rawStart = m.group(1)!;
  final rawEnd = m.group(2)!;
  if (rawStart.isEmpty && rawEnd.isEmpty) return null;
  if (rawStart.isEmpty) {
    // Suffix form: last N bytes.
    final n = int.tryParse(rawEnd);
    if (n == null || n <= 0) return null;
    final start = max(0, total - n);
    return (start: start, end: total - 1);
  }
  final start = int.tryParse(rawStart);
  if (start == null || start >= total) return null; // unsatisfiable
  final end = rawEnd.isEmpty
      ? total - 1
      : min(int.tryParse(rawEnd) ?? (total - 1), total - 1);
  if (end < start) return null;
  return (start: start, end: end);
}

/// Content-Type for the player by file extension (a wrong type mostly still
/// plays — containers self-describe — but AVPlayer is picky about mp4/mov).
String mediaMimeFor(String? name) {
  final n = (name ?? '').toLowerCase();
  if (n.endsWith('.mp4') || n.endsWith('.m4v')) return 'video/mp4';
  if (n.endsWith('.mov')) return 'video/quicktime';
  if (n.endsWith('.webm')) return 'video/webm';
  if (n.endsWith('.mkv')) return 'video/x-matroska';
  if (n.endsWith('.avi')) return 'video/x-msvideo';
  if (n.endsWith('.wav')) return 'audio/wav';
  if (n.endsWith('.mp3')) return 'audio/mpeg';
  if (n.endsWith('.m4a') || n.endsWith('.alac')) return 'audio/mp4';
  if (n.endsWith('.aac')) return 'audio/aac';
  if (n.endsWith('.flac')) return 'audio/flac';
  if (n.endsWith('.ogg') || n.endsWith('.opus')) return 'audio/ogg';
  if (n.endsWith('.aiff')) return 'audio/aiff';
  if (n.endsWith('.wma')) return 'audio/x-ms-wma';
  if (n.endsWith('.ogv')) return 'video/ogg';
  if (n.endsWith('.mpeg') || n.endsWith('.mpg')) return 'video/mpeg';
  return 'application/octet-stream';
}

/// A source, token and listening socket share one lifetime. A callback from
/// an old socket can never resolve the source or token of a replacement.
class _MediaSession {
  _MediaSession(this.source, this.mime, this.token);
  final RangeSource source;
  final String mime, token;
  final _reads = PlaybackAttempt();
  HttpServer? server;
  int requests = 0;
  int _inFlightReads = 0;
  bool get active => _reads.active;

  // Players need a handful of parallel seeks, but a stalled source must not
  // keep admitting more and more work after the caller's read timed out.
  static const maxRequests = 8;
  Future<Uint8List?> read(int offset, int length) {
    if (!active || _inFlightReads >= maxRequests) return Future.value(null);
    _inFlightReads++;
    return _reads.observe<Uint8List?>(() async {
      try {
        return await source.read(offset, length);
      } finally {
        _inFlightReads--;
      }
    });
  }

  void retire() => _reads.retire();
}

/// Serves ONE blob over loopback HTTP, in ranges, for the lifetime of a player.
class LocalMediaServer {
  /// Awaited once, between binding the socket and publishing its URL.
  @visibleForTesting
  static Future<void>? debugBindGate;

  _MediaSession? _session;
  final _closing = <Future<void>>{};
  bool _releaseFailed = false;

  /// Takes ownership of the source before the first asynchronous operation.
  Future<Uri> serve(RangeSource source, {String? name}) async {
    final String token;
    try {
      if (source.size < 0) throw StateError('Invalid media source size');
      token = _randomToken();
    } catch (_) {
      try {
        await source.dispose();
      } catch (_) {
        _releaseFailed = true;
      }
      rethrow;
    }
    final prior = _detach();
    final session = _session = _MediaSession(source, mediaMimeFor(name), token);
    HttpServer? binding;
    void requireCurrent() {
      if (!identical(_session, session) || !session.active) {
        throw StateError('serving was stopped before the server was ready');
      }
    }

    try {
      await prior;
      requireCurrent();
      final server = binding = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      requireCurrent();
      // Adopt immediately so stop can close even a not-yet-published socket.
      session.server = server;
      binding = null;
      final gate = debugBindGate;
      if (gate != null) {
        debugBindGate = null;
        await gate;
      }
      requireCurrent();
      server.listen((request) => _handle(request, session), onError: (_) {});
      return Uri.parse('http://127.0.0.1:${server.port}/m/${session.token}');
    } catch (_) {
      try {
        await binding?.close(force: true);
      } catch (_) {}
      if (identical(_session, session)) {
        try {
          await _detach();
        } catch (_) {}
      }
      rethrow;
    }
  }

  Future<void> _handle(HttpRequest req, _MediaSession session) async {
    final res = req.response;
    var admitted = false;
    var responseEnded = false;
    unawaited(
      res.done.then<void>(
        (_) {
          responseEnded = true;
        },
        onError: (Object _, StackTrace _) {
          responseEnded = true;
        },
      ),
    );
    bool current() => session.active && !responseEnded;
    try {
      if (!session.active || req.uri.path != '/m/${session.token}') {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }
      if (req.method != 'GET' && req.method != 'HEAD') {
        res.statusCode = HttpStatus.methodNotAllowed;
        res.headers.set(HttpHeaders.allowHeader, 'GET, HEAD');
        await res.close();
        return;
      }
      if (session.requests >= _MediaSession.maxRequests) {
        res.statusCode = HttpStatus.serviceUnavailable;
        await res.close();
        return;
      }
      session.requests++;
      admitted = true;
      final source = session.source;
      final total = source.size;
      res.headers
        ..set(HttpHeaders.cacheControlHeader, 'no-store, private')
        ..set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..contentType = ContentType.parse(session.mime);
      final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
      final range = parseRange(rangeHeader, total);
      if (rangeHeader != null && range == null && total > 0) {
        final m = RegExp(r'^bytes=(\d+)-').firstMatch(rangeHeader.trim());
        if (m != null && (int.tryParse(m.group(1)!) ?? 0) >= total) {
          res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
          await res.close();
          return;
        }
      }
      final int start, length;
      if (range == null) {
        res.statusCode = HttpStatus.ok;
        start = 0;
        length = total;
      } else {
        res.statusCode = HttpStatus.partialContent;
        res.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes ${range.start}-${range.end}/$total',
        );
        start = range.start;
        length = range.end - range.start + 1;
      }
      res.contentLength = length;
      if (req.method != 'HEAD') {
        // Fence before AND after every native range read. A late reply after
        // stop cannot emit bytes or initiate the next hop on the old source.
        final guarded = RangeSource(
          size: total,
          read: (offset, count) async {
            if (!current()) return null;
            final bytes = await session.read(offset, count);
            return current() ? bytes : null;
          },
        );
        await for (final chunk in rangeChunks(guarded, start, length)) {
          if (!current()) break;
          res.add(chunk);
          await res.flush();
        }
      }
      await res.close();
    } catch (_) {
      try {
        await res.close();
      } catch (_) {}
    } finally {
      if (admitted) session.requests--;
    }
  }

  /// Revoke new reads synchronously. Repeated stop joins pending releases
  /// rather than incorrectly reporting that a detached handle has closed.
  Future<void> stop() async {
    _detach();
    await Future.wait(_closing.toList());
    if (_releaseFailed) throw StateError('Media source release not confirmed');
  }

  Future<void> _detach() {
    final session = _session;
    _session = null;
    if (session == null) return Future.value();
    session.retire();
    final work = _close(session);
    _closing.add(work);
    unawaited(
      work.then<void>(
        (_) => _closing.remove(work),
        onError: (Object _, StackTrace _) {
          _releaseFailed = true;
          _closing.remove(work);
        },
      ),
    );
    return work;
  }

  Future<void> _close(_MediaSession session) async {
    // Both legs begin now; an OS socket-close refusal must not delay
    // revocation of the file/container range source.
    await Future.wait<void>([
      Future<void>.sync(() async {
        await session.server?.close(force: true);
      }),
      Future<void>.sync(session.source.dispose),
    ]);
  }

  static String _randomToken() {
    final r = Random.secure();
    return List.generate(32, (_) => r.nextInt(16).toRadixString(16)).join();
  }
}
