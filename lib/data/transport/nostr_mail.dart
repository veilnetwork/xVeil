import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../../core/ids.dart';
import '../node/veil_library.dart';
import 'veil_addressing.dart';
import 'veil_mailbox.dart';
import 'veil_transport.dart';
import 'wire_envelope.dart';

bool _sameBytes(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

typedef _MailNative =
    Pointer<Utf8> Function(Pointer<Uint8>, Pointer<Uint8>, Size);
typedef _Mail = Pointer<Utf8> Function(Pointer<Uint8>, Pointer<Uint8>, int);

/// Event authors are disposable. Only the authenticated Veil envelope identifies
/// a contact. No xVeil identity key is passed to the Nostr signer.
class NostrMailEvents {
  NostrMailEvents._(DynamicLibrary lib)
    : _sign = lib.lookupFunction<_MailNative, _Mail>('veil_nostr_mail_event'),
      _check = lib.lookupFunction<_MailNative, _Mail>('veil_nostr_mail_verify'),
      _free = lib
          .lookupFunction<
            Void Function(Pointer<Utf8>),
            void Function(Pointer<Utf8>)
          >('veil_free_string');

  static NostrMailEvents? load({DynamicLibrary? library}) {
    final lib = verifiedVeilLibrary(lib: library);
    if (!lib.providesSymbol('veil_nostr_mail_event') ||
        !lib.providesSymbol('veil_nostr_mail_verify')) {
      return null;
    }
    return NostrMailEvents._(lib);
  }

  final _Mail _sign;
  final _Mail _check;
  final void Function(Pointer<Utf8>) _free;

  String? _call(_Mail fn, Uint8List label, Uint8List bytes) {
    if (label.length != 32 || bytes.isEmpty || bytes.length > 49152) {
      return null;
    }
    return using((arena) {
      final tag = arena<Uint8>(32)..asTypedList(32).setAll(0, label);
      final input = arena<Uint8>(bytes.length)
        ..asTypedList(bytes.length).setAll(0, bytes);
      final out = fn(tag, input, bytes.length);
      if (out == nullptr) return null;
      try {
        return out.toDartString();
      } finally {
        _free(out);
      }
    });
  }

  Map<String, dynamic>? signSealed(Uint8List label, Uint8List sealed) {
    final raw = _call(_sign, label, sealed);
    return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
  }

  Uint8List? verify(Uint8List label, Map<String, dynamic> event) {
    final raw = _call(_check, label, utf8.encode(jsonEncode(event)));
    return raw == null ? null : base64Decode(raw);
  }
}

/// Explicit WSS endpoints only. No fallback to public discovery relays.
class NostrMailRelay {
  NostrMailRelay(this.url, this.events) {
    if (url.scheme != 'wss' ||
        url.port > 65535 ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        url.hasFragment ||
        url.hasQuery ||
        url.port == 0 && url.hasPort) {
      throw const FormatException('Expected a WSS relay URL');
    }
  }

  final Uri url;
  final NostrMailEvents events;
  static const _timeout = Duration(seconds: 8);

  Future<void> _exchange(
    List<Object> request,
    bool Function(List<dynamic>) receive,
  ) async {
    final client = HttpClient()..connectionTimeout = _timeout;
    WebSocket? socket;
    var finished = false;
    Future<void> run() async {
      final ws = await WebSocket.connect(
        url.toString(),
        customClient: client,
        compression: CompressionOptions.compressionOff,
      );
      if (finished) {
        await ws.close();
        return;
      }
      socket = ws;
      ws.add(jsonEncode(request));
      var budget = 1024 * 1024;
      await for (final frame in ws.take(128)) {
        if (finished || frame is! String || frame.length > 65536) break;
        budget -= frame.length;
        if (budget < 0) break;
        try {
          final msg = jsonDecode(frame);
          if (msg is List && receive(msg)) break;
        } on FormatException {
          continue;
        }
      }
    }

    try {
      await run().timeout(_timeout);
    } finally {
      finished = true;
      socket?.close().ignore();
      client.close(force: true);
    }
  }

  /// A true result means only that this relay accepted the exact event.
  Future<bool> publish(Map<String, dynamic> event) async {
    var accepted = false;
    await _exchange(['EVENT', event], (msg) {
      if (msg.length < 3 || msg[0] != 'OK' || msg[1] != event['id']) {
        return false;
      }
      accepted = msg[2] == true;
      return true;
    });
    return accepted;
  }

  // One relay instance per route. Keep only a single in-memory history
  // cursor. Always poll the newest events too, so catching up cannot block
  // a new receipt. The timestamp boundary is inclusive (second precision).
  ({String label, int until, int limit})? _history;

  Future<Map<String, Uint8List>> fetch(Uint8List label) async {
    if (label.length != 32) throw ArgumentError('Expected 32-byte label');
    final hex = label.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final rows = <String, Uint8List>{};
    final since = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 86400;
    Future<int?> page(int limit, {int? until}) async {
      const sub = 'inbox';
      final ids = <String>{};
      int? oldest;
      var ended = false;
      await _exchange(
        [
          'REQ',
          sub,
          {
            'kinds': [30078],
            '#d': [hex],
            'since': since,
            'until': ?until,
            'limit': limit,
          },
        ],
        (msg) {
          if (msg.length < 2 || msg[1] != sub) return false;
          if (msg[0] == 'EOSE') {
            ended = true;
            return true;
          }
          if (msg[0] == 'CLOSED') return true;
          if (msg[0] != 'EVENT' || msg.length != 3) return false;
          final event = msg[2];
          if (event is! Map<String, dynamic>) return false;
          final time = event['created_at'];
          if (time is! int || time < since || (until != null && time > until)) {
            return false;
          }
          final blob = events.verify(label, event);
          if (blob == null) return false;
          final id = event['id'] as String;
          ids.add(id);
          rows[id] = blob;
          if (oldest == null || time < oldest!) oldest = time;
          return ids.length >= limit;
        },
      );
      // A frame/byte budget cutoff is not proof of an exhausted page.
      return ended && ids.length < limit ? null : oldest;
    }

    final head = await page(32);
    final cursor = _history;
    if (cursor == null || cursor.label != hex || cursor.until < since) {
      _history = head == null ? null : (label: hex, until: head, limit: 64);
    }
    final older = _history;
    if (older != null) {
      try {
        final next = await page(older.limit, until: older.until);
        if (next == null) {
          _history = null;
        } else if (next < older.until) {
          _history = (label: hex, until: next, limit: 64);
        } else if (older.limit < 128) {
          _history = (label: hex, until: next, limit: 128);
        } else {
          // A saturated single second has no finer time cursor. Continue
          // to older seconds rather than starving the rest of the queue.
          _history = (label: hex, until: next - 1, limit: 64);
        }
      } on Exception {
        // Preserve the history cursor and deliver the head despite a failure.
      }
    }
    return rows;
  }
}

/// A directed, explicitly enabled route. Labels are random per contact and
/// direction and must be exchanged over an authenticated channel in advance.
class NostrChatRoute {
  NostrChatRoute({
    required this.me,
    required this.peer,
    required this.crypto,
    required this.allowed,
    required List<NostrMailRelay> relays,
    required Uint8List incoming,
    required Uint8List outgoing,
  }) : _incoming = Uint8List.fromList(incoming),
       _outgoing = Uint8List.fromList(outgoing),
       _relays = List.unmodifiable(relays) {
    if (me == peer ||
        incoming.length != 32 ||
        outgoing.length != 32 ||
        _sameBytes(incoming, outgoing) ||
        relays.isEmpty ||
        relays.length > 4) {
      throw ArgumentError('Invalid Nostr route');
    }
  }

  final NodeId me;
  final NodeId peer;
  final VeilMailboxCrypto crypto;
  final Future<bool> Function() allowed;
  final Uint8List _incoming;
  final Uint8List _outgoing;
  final List<NostrMailRelay> _relays;
  bool _closed = false;
  bool _reading = false;
  final _consumed = <String>{};
  void close() => _closed = true;
  Future<bool> _active() async => !_closed && await allowed() && !_closed;

  static bool _chat(Uint8List wire) {
    if (wire.length > 16384) return false;
    final envelope = WireEnvelope.decode(wire);
    if (envelope.id?.isNotEmpty != true) return false;
    final kind = envelope.kind;
    return kind == WireKind.message || kind == WireKind.ack;
  }

  final _writing = <String>{};

  Future<int> deposit(Uint8List wire) async {
    if (_closed || _writing.length >= 4 || wire.length > 16384) return 0;
    final envelope = WireEnvelope.decode(wire);
    final id = envelope.id;
    if (id == null || id.isEmpty) return 0;
    final key = '${envelope.kind.name}:$id';
    if (!_writing.add(key)) return 0;
    try {
      return await _publish(wire);
    } finally {
      _writing.remove(key);
    }
  }

  Future<int> _publish(Uint8List wire) async {
    if (!_chat(wire) || !await _active()) return 0;
    final sealed = await crypto.seal(
      recipient: peer,
      appId: chatAppIdFor(peer),
      endpointId: veilChatEndpointId,
      data: wire,
    );
    final event = _relays.first.events.signSealed(_outgoing, sealed);
    if (event == null || !await _active()) return 0;
    final results = await Future.wait(
      _relays.map((relay) async {
        try {
          return await relay.publish(event);
        } catch (_) {
          return false;
        }
      }),
    );
    return results.where((ok) => ok).length;
  }

  Future<void> drain(Future<void> Function(InboundMessage) deliver) async {
    if (_reading || _closed) return;
    _reading = true;
    try {
      if (!await _active()) return;
      final batches = await Future.wait(
        _relays.map((relay) async {
          try {
            return await relay.fetch(_incoming);
          } catch (_) {
            return <String, Uint8List>{};
          }
        }),
      );
      final rows = {for (final batch in batches) ...batch};
      for (final MapEntry(key: eventId, value: blob) in rows.entries) {
        if (_consumed.contains(eventId)) continue;
        if (!await _active()) return;
        try {
          final opened = await crypto.open(blob: blob, ourCertVersion: 0);
          if (opened.verifiedSender != peer ||
              opened.endpointId != veilChatEndpointId ||
              !_sameBytes(opened.appId, chatAppIdFor(me)) ||
              !_chat(opened.data)) {
            continue;
          }
          if (!await _active()) return;
          var declined = false;
          await deliver(
            InboundMessage(
              src: peer,
              payload: opened.data,
              provenance: SenderProvenance.signed,
              onDeclined: (_) => declined = true,
            ),
          );
          if (!declined) {
            _consumed.add(eventId);
            if (_consumed.length > 256) _consumed.remove(_consumed.first);
          }
        } catch (_) {
          // A failed open cannot consume another event or acknowledge it.
        }
      }
    } finally {
      _reading = false;
    }
  }
}
