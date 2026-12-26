import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../../core/ids.dart';
import '../../crypto/blake3.dart';
import '../node/volunteer_offer.dart';
import '../node/veil_library.dart';
import 'nostr_group_content.dart';
import 'nostr_device_code.dart';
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
    : _lib = lib,
      _sign = lib.lookupFunction<_MailNative, _Mail>('veil_nostr_mail_event'),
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

  final DynamicLibrary _lib;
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
  // Only successful exchanges on this in-memory route count. No probe
  // traffic, event identifiers, addresses or timestamps are stored.
  final _responseAge = Stopwatch();
  bool get recentlyResponded =>
      _responseAge.isRunning &&
      _responseAge.elapsed < const Duration(minutes: 1);
  void _responded() => _responseAge
    ..reset()
    ..start();
  static const _timeout = Duration(seconds: 8);

  Future<void> _exchange(
    List<Object> request,
    FutureOr<bool> Function(List<dynamic>) receive, {
    Future<bool> Function()? allowed,
    Future<void>? stop,
  }) async {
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
      if (allowed != null && (!await allowed() || finished)) return;
      ws.add(jsonEncode(request));
      var budget = 1024 * 1024;
      await for (final frame in ws.take(128)) {
        if (finished || frame is! String || frame.length > 65536) break;
        budget -= frame.length;
        if (budget < 0) break;
        try {
          final msg = jsonDecode(frame);
          if (msg is List && await receive(msg)) break;
        } on FormatException {
          continue;
        }
      }
    }

    try {
      if (stop == null) {
        await run().timeout(_timeout);
      } else {
        await Future.any([run(), stop]);
      }
    } finally {
      finished = true;
      socket?.close().ignore();
      client.close(force: true);
    }
  }

  /// Keep a bounded reply subscription open past EOSE for new events.
  /// The calling route filters endpoint and group replies separately.
  Future<void> watchReplies(
    Uint8List label, {
    required Future<bool> Function() allowed,
    required Future<void> stop,
    required Future<void> Function(String, Uint8List) receive,
  }) async {
    await _read(
      label,
      allowed: allowed,
      latestOffers: true,
      live: (stop: stop, receive: receive),
    );
  }

  /// A true result means only that this relay accepted the exact event.
  Future<bool> publish(
    Map<String, dynamic> event, {
    Future<bool> Function()? allowed,
    void Function()? onRejected,
  }) async {
    var accepted = false;
    await _exchange(['EVENT', event], (msg) {
      if (msg.length < 3 || msg[0] != 'OK' || msg[1] != event['id']) {
        return false;
      }
      accepted = msg[2] == true;
      if (msg[2] == false) onRejected?.call();
      if (accepted) _responded();
      return true;
    }, allowed: allowed);
    return accepted;
  }

  // Each route has its own relay instance. Keep the newest subscription
  // independent of history so a backlog cannot hide a new receipt.
  _History? _history;
  String? _lastHead;
  String? _stalledHead;
  int _rescanAt = 0;

  Future<Map<String, Uint8List>> fetch(
    Uint8List label, {
    required Future<bool> Function() allowed,
    bool latestOffers = false,
  }) => _read(label, allowed: allowed, latestOffers: latestOffers);

  Future<Map<String, Uint8List>> _read(
    Uint8List label, {
    required Future<bool> Function() allowed,
    required bool latestOffers,
    ({Future<void> stop, Future<void> Function(String, Uint8List) receive})?
    live,
  }) async {
    if (label.length != 32) throw ArgumentError('Expected 32-byte label');
    final hex = label.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final rows = <String, Uint8List>{};
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final since = now - (latestOffers ? 900 : 86400);

    Future<_Page> page(
      int limit, {
      int? until,
      _Range? range,
      bool secondary = false,
      _Page? partial,
    }) async {
      const sub = 'inbox';
      final result = partial ?? _Page();
      final start = range == null ? since : until!;
      final buckets = range == null
          ? null
          : {
              for (var i = range.first; i < range.end; i++)
                i.toRadixString(16).padLeft(2, '0'),
            };
      // A route may be restored or revoked while WSS connects. Never send
      // the mailbox label in that case, or advance a history cursor as if
      // a withheld page were an empty reply.
      Future<bool> permitted() async {
        if (!await allowed()) throw const _SubscriptionStopped();
        return true;
      }

      await permitted();
      await _exchange(
        [
          'REQ',
          sub,
          {
            'kinds': [30078],
            '#d': [hex],
            if (buckets != null) (secondary ? '#c' : '#b'): buckets.toList(),
            'since': start,
            'until': ?until,
            'limit': limit,
          },
        ],
        (msg) async {
          if (msg.length < 2 || msg[1] != sub) return false;
          if (msg[0] == 'EOSE') {
            _responded();
            result.ended = true;
            return live == null;
          }
          if (msg[0] == 'CLOSED') {
            result.closed = true;
            return true;
          }
          if (msg[0] != 'EVENT' || msg.length != 3) return false;
          final event = msg[2];
          if (event is! Map<String, dynamic>) return false;
          final time = event['created_at'];
          if (time is! int || time < start || (until != null && time > until)) {
            return false;
          }
          final blob = events.verify(label, event);
          if (blob == null) return false;
          _responded();
          if (live != null) {
            // Same filter as the ordinary head page. Only the lifetime
            // changes. The socket frame and byte limits still apply.
            await live.receive(event['id'] as String, blob);
            return false;
          }
          // Native verification binds each index to the disposable author.
          final tags = event['tags'] as List;
          final first = tags.length >= 3 ? tags[2][1] as String : null;
          final second = tags.length >= 4 ? tags[3][1] as String : null;
          final bucket = secondary ? second : first;
          final id = event['id'] as String;
          if (buckets != null && !buckets.contains(bucket)) {
            result.ignoredFilter = true;
            return false;
          }
          rows[id] = blob;
          result.ids.add(id);
          result.first = first;
          result.second = second;
          if (result.oldest == null || time < result.oldest!) {
            result.oldest = time;
          }
          return result.ids.length >= limit;
        },
        allowed: permitted,
        stop: live?.stop,
      );
      return result;
    }

    if (latestOffers) {
      await page(8);
      return rows;
    }
    final head = _Page();
    try {
      await page(32, partial: head);
      _stalledHead = null;
    } on _SubscriptionStopped {
      return rows;
    } on TimeoutException {
      if (rows.isEmpty) rethrow;
      // Deliver a partial head promptly. If the same prefix keeps arriving
      // without EOSE, try one inclusive history read. Neither incomplete
      // page can advance the normal cursor or skip the boundary second.
      final key = '$hex:${(head.ids.toList()..sort()).join()}';
      final repeated = _stalledHead == key;
      _stalledHead = key;
      if (repeated) {
        try {
          await page(64, until: head.oldest!);
        } on Exception {
          // Keep the verified rows from either request.
        }
      }
      return rows;
    }
    if (_history?.label != hex || (_history?.until ?? 0) < since) {
      _history = null;
    }
    if (_history == null && head.oldest != null) {
      // Even a short EOSE can be a silently capped page. Probe the
      // inclusive boundary, but avoid rescanning unchanged history on
      // every poll. Revisit it periodically for late arrivals.
      final key = '$hex:${(head.ids.toList()..sort()).join()}';
      if (_lastHead != key || now >= _rescanAt) {
        _history = _History(hex, head.oldest!, head.ids.length, key);
      }
    }
    final history = _history;
    if (history == null) return rows;
    try {
      if (history.pending.isEmpty) {
        final older = await page(64, until: history.until);
        final oldest = older.oldest;
        if (oldest == null) {
          if (older.ended) {
            _lastHead = history.head;
            _rescanAt = now + 300;
            _history = null;
          }
          return rows;
        }
        if (oldest < history.until) {
          history.until = oldest;
          history.capacity = older.ids.length;
          return rows;
        }
        if (older.first != null &&
            (!older.ended || older.ids.length >= history.capacity)) {
          // A single second fills the page. Divide the public author byte
          // into disjoint sets instead of discarding the boundary second.
          history.capacity = older.ids.length;
          history.begin(older);
        } else {
          history.until--;
        }
      }
      // At most two extra requests per poll, each with the usual byte,
      // frame and time bounds. Keep unfinished ranges for the next tick.
      for (var i = 0; i < 2 && history.pending.isNotEmpty; i++) {
        final range = history.pending.first;
        final batch = await page(
          64,
          until: history.until,
          range: range,
          secondary: history.secondary,
        );
        history.pending.removeAt(0);
        history.missing.removeAll(batch.ids);
        final full =
            batch.ids.isNotEmpty &&
            (!batch.ended || batch.ids.length >= history.capacity);
        final unsupported = batch.closed || batch.ignoredFilter;
        if (!history.secondary &&
            history.boundary.second != null &&
            (unsupported ||
                (full && range.end - range.first == 1) ||
                (history.pending.isEmpty &&
                    (history.missing.isNotEmpty || history.capacity == 1)))) {
          // Some relays reject or silently ignore tag filters. A full
          // single author bucket also needs an independent partition.
          history.useSecondary();
        } else if (unsupported) {
          history.pending.clear();
          // A temporary refusal must not bury the boundary behind the
          // idle rescan. Re-read it on the next poll, once per second of
          // history, so a permanently incompatible relay cannot stall us.
          if (history.retriedUntil != history.until) {
            history.retriedUntil = history.until;
            break;
          }
        } else if (full) {
          history.split(range, batch);
        }
        if (history.pending.isEmpty) history.until--;
      }
    } on Exception {
      // Keep the cursor for the next poll. The head is still usable.
    }
    return rows;
  }
}

class _SubscriptionStopped implements Exception {
  const _SubscriptionStopped();
}

class _Page {
  final ids = <String>{};
  int? oldest;
  String? first;
  String? second;
  bool ignoredFilter = false;
  bool ended = false;
  bool closed = false;
}

typedef _Range = ({int first, int end});

class _History {
  _History(this.label, this.until, this.capacity, this.head);
  final String label;
  final String head;
  int until;
  int? retriedUntil;
  int capacity;
  final pending = <_Range>[];

  bool secondary = false;
  late _Page boundary;
  // At most one page of IDs, even when a relay returns changing data.
  final missing = <String>{};

  void begin(_Page page) {
    secondary = false;
    boundary = page;
    missing.clear();
    missing.addAll(page.ids);
    split((first: 0, end: 256), page);
  }

  void useSecondary() {
    secondary = true;
    missing.clear();
    pending.clear();
    split((first: 0, end: 256), boundary);
  }

  void split(_Range range, _Page page) {
    if (range.end - range.first < 2) return;
    if (capacity == 1 && page.ids.length == 1) {
      // Skip the known prefix instead of bisecting a lone message on
      // every rescan of an idle chat. Each filter has at most 128 terms.
      final omit = int.parse(
        (secondary ? page.second : page.first)!,
        radix: 16,
      );
      for (final (start, end) in [(range.first, omit), (omit + 1, range.end)]) {
        for (var i = start; i < end; i += 128) {
          pending.add((first: i, end: i + 128 < end ? i + 128 : end));
        }
      }
      return;
    }
    final mid = (range.first + range.end) ~/ 2;
    pending.add((first: range.first, end: mid));
    pending.add((first: mid, end: range.end));
  }
}

enum NostrWriteFailure {
  rejected,
  unconfirmed,
  timeout,
  transport,
  preparation,
}

/// A directed, explicitly enabled route. Labels are random per contact and
/// direction and must be exchanged over an authenticated channel in advance.
class NostrChatRoute {
  NostrChatRoute({
    required this.me,
    required this.peer,
    required this.crypto,
    required this.allowed,
    required this.accepted,
    this.groups = false,
    this.allowEndpoints,
    this.onEndpointReply,
    this.onGroupReply,
    this.deviceRoute,
    this.deviceCode,
    required List<NostrMailRelay> relays,
    required Uint8List incoming,
    required Uint8List outgoing,
  }) : _incoming = Uint8List.fromList(incoming),
       _outgoing = Uint8List.fromList(outgoing),
       _relays = List.unmodifiable(relays) {
    if ((deviceCode != null &&
            (deviceRoute == null ||
                groups ||
                allowEndpoints == null ||
                !_sameBytes(incoming, deviceCode!.incoming) ||
                !_sameBytes(outgoing, deviceCode!.outgoing))) ||
        me == peer ||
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
  final Future<bool> Function() accepted;
  final bool groups;
  final Future<void> Function(InboundMessage)? onEndpointReply;
  final Future<void> Function(InboundMessage)? onGroupReply;
  late final _requested = NostrGroupRequests(me, peer);
  late final _received = NostrGroupRequests(peer, me);
  // Null for a mailbox without explicit address-sharing consent.
  final Future<bool> Function()? allowEndpoints;

  /// After linking, a mailbox addressed to a device opens under the shared
  /// identity. Never substitute that identity for a chat sender. Only the
  /// endpoint verifier can process an offer on this device-pair route.
  final ({NodeId identity, bool Function(String body) offer})? deviceRoute;
  final NostrDeviceCode? deviceCode;
  final Uint8List _incoming;
  final Uint8List _outgoing;
  final List<NostrMailRelay> _relays;
  bool get recentlyResponded =>
      !_closed && _relays.any((r) => r.recentlyResponded);
  bool _closed = false;
  bool _reading = false;
  final _consumed = <String>{};
  void close() {
    _closed = true;
    stopReplies();
  }

  // Selection hint only. Every actual deposit still checks current policy.
  bool _lastPermitted = false;
  int _check = 0;
  bool get groupRelayResponded =>
      groups && _lastPermitted && recentlyResponded && writeFailure == null;

  // A read response cannot clear a failed publication. Keep the same
  // observation window as the relay, without retaining its free-form text.
  final _failureAge = Stopwatch();
  NostrWriteFailure? _failure;
  int _startedWrite = 0, _completedWrite = 0;
  NostrWriteFailure? get writeFailure =>
      !_closed && _failureAge.elapsed < const Duration(minutes: 1)
      ? _failure
      : null;

  void _observeWrite(int sequence, NostrWriteFailure? failure) {
    if (_closed || sequence < _completedWrite) return;
    _completedWrite = sequence;
    _failure = failure;
    _failureAge
      ..reset()
      ..start();
  }

  Future<bool> _active() async {
    final check = ++_check;
    final contact = _contactRevision;
    final fallback = _fallbackRevision;
    var permitted = false;
    try {
      permitted =
          !_closed &&
          await allowed() &&
          contact == _contactRevision &&
          fallback == _fallbackRevision;
      return permitted;
    } finally {
      if (_check == check) _lastPermitted = permitted;
    }
  }

  // Allow only the durable group frames belonging to this direction. A
  // transfer ACK names the original destination, opposite to the ACK path.
  static final _groupId = RegExp(
    r'^grp:[0-9a-f]{64}:[0-9a-f]{64}:([0-9a-f]{64})$',
  );
  static final _chunkId = RegExp(
    r'^grpc:grp:[0-9a-f]{64}:[0-9a-f]{64}:([0-9a-f]{64}):[0-9]{1,6}$',
  );

  static const _communityFrames = {
    WireKind.spaceInvite: 'space-invite:',
    WireKind.spaceInviteDecision: 'space-invite-decision:',
    WireKind.spaceJoinRequest: 'space-join-request:',
    WireKind.spaceJoinDecision: 'space-join-decision:',
  };
  static final _requestId = RegExp(r'^[0-9a-f]{64}$');

  bool _communityId(String id, String prefix) =>
      groups &&
      id.length == prefix.length + 64 &&
      id.startsWith(prefix) &&
      _requestId.hasMatch(id.substring(prefix.length));

  static const _endpointPrefix = 'p2p:ep:';

  bool _isEndpoint(WireEnvelope envelope) =>
      envelope.kind == WireKind.p2pEndpoints ||
      (envelope.kind == WireKind.ack &&
          envelope.id?.startsWith(_endpointPrefix) == true);

  // The relay can retain a sealed offer beyond a device restart. Do not
  // let the mailbox history become a new source of stale dial targets.
  bool _freshEndpoint(WireEnvelope envelope) {
    final ack = envelope.kind == WireKind.ack;
    final id = ack ? envelope.id : envelope.frameId;
    if (allowEndpoints == null ||
        id == null ||
        id.length > 32 ||
        !id.startsWith(_endpointPrefix)) {
      return false;
    }
    final ts = int.tryParse(id.substring(_endpointPrefix.length));
    final now = DateTime.now().millisecondsSinceEpoch;
    if (ts == null ||
        id != '$_endpointPrefix$ts' ||
        ts < now - 120000 ||
        ts > now + 30000) {
      return false;
    }
    if (ack) return envelope.body.isEmpty && envelope.frameId == null;
    if (envelope.id != null) return false;
    try {
      final body = jsonDecode(envelope.body);
      return body is Map &&
          body['v'] == 1 &&
          body['ts'] == ts &&
          body['e'] is List &&
          (body['e'] as List).isNotEmpty;
    } on FormatException {
      return false;
    }
  }

  Future<bool> _endpointPermitted(WireEnvelope envelope) async {
    if (!_isEndpoint(envelope)) return true;
    if (_closed || !_freshEndpoint(envelope)) return false;
    try {
      return await allowEndpoints!().timeout(const Duration(seconds: 2)) &&
          !_closed &&
          _freshEndpoint(envelope);
    } on Exception {
      return false;
    }
  }

  String? _mailId(WireEnvelope envelope, {required bool sending}) {
    final id = envelope.id;
    if (_isEndpoint(envelope)) {
      if (!_freshEndpoint(envelope)) return null;
      return envelope.kind == WireKind.ack ? id : envelope.frameId;
    }
    switch (envelope.kind) {
      case WireKind.message:
        return id;
      case WireKind.groupContentRequest:
        if (!groups) return null;
        return (sending ? _requested : _received).admit(envelope);
      case WireKind.groupContentManifest:
        if (!groups || sending) return null;
        return _requested.reference(envelope, sending: false)?.frameId;
      case WireKind.ack:
        if (id == null) return null;
        if (id.startsWith('gcr:')) {
          if (envelope.frameId != null || envelope.body.isNotEmpty) return null;
          return groups && (sending ? _received : _requested).active(id)
              ? id
              : null;
        }
        for (final prefix in _communityFrames.values) {
          if (id.startsWith(prefix)) {
            return _communityId(id, prefix) ? id : null;
          }
        }
        if (!id.startsWith('grp:') &&
            !id.startsWith('grpc:') &&
            !id.startsWith('grpa:')) {
          return id;
        }
        if (!groups || id.length > 340) return null;
        final match = id.startsWith('grpc:')
            ? _chunkId.firstMatch(id)
            : _groupId.firstMatch(
                id.startsWith('grpa:') ? id.substring(5) : id,
              );
        return match?.group(1) == (sending ? me : peer).hex ? id : null;
      case WireKind.groupEntry:
      case WireKind.groupEntryChunk:
        final fid = envelope.frameId;
        if (!groups || fid == null || fid.length > 340 || id != null) {
          return null;
        }
        final pattern = envelope.kind == WireKind.groupEntry
            ? _groupId
            : _chunkId;
        return pattern.firstMatch(fid)?.group(1) == (sending ? peer : me).hex
            ? fid
            : null;
      default:
        final fid = envelope.frameId;
        final prefix = _communityFrames[envelope.kind];
        return prefix != null &&
                id == null &&
                fid != null &&
                _communityId(fid, prefix)
            ? fid
            : null;
    }
  }

  // A policy change recreates the route, but the same mailbox still has
  // the same history. Replaying a full page can crowd out fresh receipts.
  void retainConsumedFrom(NostrChatRoute previous) {
    if (me == previous.me &&
        peer == previous.peer &&
        _sameBytes(_incoming, previous._incoming)) {
      _consumed.addAll(previous._consumed);
    }
  }

  final _writing = <String>{};
  // A membership snapshot can exceed four chunks. Let a bounded burst
  // follow the active writers, otherwise the tail waits for outbox backoff.
  final _waitingChunks = <String, Completer<bool>>{};
  final _elapsed = Stopwatch()..start();
  final _published = <String, Duration>{};

  /// Stand diagnostic for a fresh route. This says nothing about delivery.
  bool get hasAcceptedDeposit => _published.isNotEmpty;

  /// Stand observation of ordinary polling. No labels or payloads are kept.
  void Function(int verified, int timeouts, int errors)? onPollForTest;

  // Check routing fields on our outbound frame. The receiving endpoint
  // service verifies the actual device signature and identity binding.
  bool _targetsPeer(Object? proof, NodeId owner) =>
      proof is Map &&
      proof['owner'] == owner.hex &&
      proof['to'] == peer.hex &&
      proof['key'] is String &&
      (proof['key'] as String).length == 44 &&
      proof['sig'] is String &&
      (proof['sig'] as String).length == 88;

  Future<int> deposit(
    Uint8List wire, {
    bool Function(String frameId)? groupCurrent,
    void Function(String frameId)? onGroupRefused,
  }) async {
    if (_closed || wire.length > 16384) return 0;
    var envelope = WireEnvelope.decode(wire);
    final device = deviceRoute;
    if (device != null) {
      // Only publish an offer meant for this pair. In particular, never
      // forward a pending unsigned LAN announcement from before linking.
      if (envelope.kind != WireKind.p2pEndpoints) return 0;
      try {
        final body = jsonDecode(envelope.body);
        if (body is! Map || body['d'] != me.hex) return 0;
        if (!_targetsPeer(body['y'], device.identity)) return 0;
      } on FormatException {
        return 0;
      }
    }
    if (_writing.length >= 4 &&
        (envelope.kind != WireKind.groupEntryChunk ||
            _waitingChunks.length >= 12)) {
      return 0;
    }
    final String? id;
    if (envelope.kind == WireKind.groupContentManifest) {
      if (!groups) return 0;
      final hint = _received.reference(envelope, sending: true);
      if (hint == null) return 0;
      envelope = hint;
      wire = hint.encode();
      id = hint.frameId;
    } else {
      id = _mailId(envelope, sending: true);
    }
    if (id == null || id.isEmpty) return 0;
    // A revoke followed by a new grant must not authorize old work.
    final contact = _contactRevision;
    final endpoint = _isEndpoint(envelope) ? _endpointRevision : null;
    // Both queued chunks and relay connection setup can outlive the
    // group binding under which the outbox admitted this snapshot.
    final snapshot =
        envelope.kind == WireKind.groupEntry ||
        envelope.kind == WireKind.groupEntryChunk;
    bool current() =>
        !_closed &&
        contact == _contactRevision &&
        (endpoint == null || endpoint == _endpointRevision) &&
        (!snapshot || groupCurrent == null || groupCurrent(id!));
    final key = '${envelope.kind.name}:$id';
    // Keep the first retry in a fresh second for relays with capped history.
    // After that, at most one successful deposit per normal mailbox poll.
    // Failed writes and other transports retain their own retry schedules.
    final next = _published[key];
    if (next != null && _elapsed.elapsed < next) {
      return 0;
    }
    if (_writing.contains(key) || _waitingChunks.containsKey(key)) return 0;
    if (_writing.length < 4) {
      _writing.add(key);
    } else {
      wire = Uint8List.fromList(wire);
      final ready = _waitingChunks[key] = Completer<bool>();
      if (!await ready.future) return 0;
    }
    try {
      final fallback = _fallbackRevision;
      final freshGroup = next == null && snapshot;
      final window = _groupWindow;
      final results = freshGroup && window != null
          ? <NostrMailRelay, bool>{}
          : null;
      final accepted = await _publish(wire, envelope, current, results);
      // A relay can confirm an event already sent after consent changed.
      // Report that acceptance without opening a new subscription.
      if (!current()) return accepted;
      if (accepted > 0 && id.length <= 340) {
        _published.remove(key);
        _published[key] =
            _elapsed.elapsed +
            Duration(
              seconds: next == null && envelope.kind == WireKind.message
                  ? 1
                  : 30,
            );
        if (_published.length > 256) _published.remove(_published.keys.first);
      }
      if (accepted > 0 && envelope.kind == WireKind.p2pEndpoints) {
        _watchReplies(envelope);
      } else if (freshGroup && fallback == _fallbackRevision) {
        final recovered = <NostrMailRelay>{};
        if (results != null && identical(window, _groupWindow)) {
          var refused = false;
          for (final entry in results.entries) {
            final key = (entry.key, id);
            if (entry.value) {
              if (_refusedGroups.remove(key)) recovered.add(entry.key);
            } else if (accepted == 0 && _refusedGroups.length < 16) {
              if (_refusedGroups.add(key)) refused = true;
            }
          }
          if (refused && envelope.kind == WireKind.groupEntry) {
            onGroupRefused?.call(id);
          }
        }
        if (accepted > 0) _watchGroupReplies(id, recovered);
      }
      return accepted;
    } finally {
      _writing.remove(key);
      if (_waitingChunks.isNotEmpty) {
        final next = _waitingChunks.keys.first;
        _writing.add(next);
        _waitingChunks.remove(next)!.complete(true);
      }
    }
  }

  Future<int> _publish(
    Uint8List wire,
    WireEnvelope envelope,
    bool Function() current,
    Map<NostrMailRelay, bool>? results,
  ) async {
    Future<bool> permitted() async {
      final fallback = _fallbackRevision;
      if (!current() ||
          !await _active() ||
          !await _endpointPermitted(envelope) ||
          fallback != _fallbackRevision ||
          !current()) {
        return false;
      }
      if (envelope.kind == WireKind.ack && envelope.id!.startsWith('gcr:')) {
        return _received.active(envelope.id!);
      }
      if (envelope.kind == WireKind.groupContentRequest) {
        return _requested.active(envelope.frameId!);
      }
      if (envelope.kind == WireKind.groupContentManifest) {
        return _received.active(envelope.frameId!);
      }
      return true;
    }

    if (!await permitted()) return 0;
    return _send(
      wire,
      _outgoing,
      chatAppIdFor(peer),
      permitted,
      confirmed: results,
    );
  }

  static Uint8List _offerLabel(Uint8List label) =>
      blake3DeriveKey('xveil.volunteer.label.v1', label);
  static Uint8List _offerApp(NodeId id) =>
      deriveAppId(id, 'xveil', 'volunteer.v1');

  Future<int> shareOffer(VolunteerOffer offer, bool Function() consent) async {
    if (deviceRoute != null) return 0;
    final contact = _contactRevision;
    bool current() => contact == _contactRevision && consent();
    Future<bool> permitted() async =>
        current() &&
        offer.current &&
        await _active() &&
        current() &&
        offer.current;
    if (!await permitted()) return 0;
    return _send(
      utf8.encode(offer.wire),
      _offerLabel(_outgoing),
      _offerApp(peer),
      permitted,
    );
  }

  Future<VolunteerOffer?> findOffer(bool Function() consent) async {
    if (deviceRoute != null) return null;
    final contact = _contactRevision;
    bool current() => contact == _contactRevision && consent();
    Future<bool> permitted() async => current() && await _active() && current();
    if (!await permitted()) return null;
    final batches = await Future.wait(
      _relays.map((relay) async {
        try {
          return await relay.fetch(
            _offerLabel(_incoming),
            allowed: permitted,
            latestOffers: true,
          );
        } catch (_) {
          return <String, Uint8List>{};
        }
      }),
    );
    VolunteerOffer? best;
    final rows = {for (final batch in batches) ...batch};
    for (final blob in rows.values) {
      if (_closed || !current()) return null;
      try {
        final opened = await crypto.open(blob: blob, ourCertVersion: 0);
        if (opened.verifiedSender != peer ||
            opened.endpointId != veilChatEndpointId ||
            !_sameBytes(opened.appId, _offerApp(me)) ||
            opened.data.length > 2048) {
          continue;
        }
        final offer = VolunteerOffer.verify(
          utf8.decode(opened.data),
          lib: _relays.first.events._lib,
        );
        if (offer != null && (best == null || offer.issued > best.issued)) {
          best = offer;
        }
      } catch (_) {
        continue;
      }
    }
    return await permitted() && best?.current == true ? best : null;
  }

  Future<int> _send(
    Uint8List wire,
    Uint8List label,
    Uint8List app,
    Future<bool> Function() permitted, {
    Map<NostrMailRelay, bool>? confirmed,
  }) async {
    final sequence = ++_startedWrite;
    final Map<String, dynamic>? event;
    try {
      final code = deviceCode;
      final sealed = code != null
          ? await code.seal(wire)
          : await crypto.seal(
              recipient: peer,
              appId: app,
              endpointId: veilChatEndpointId,
              data: wire,
            );
      event = _relays.first.events.signSealed(label, sealed);
    } catch (_) {
      _observeWrite(sequence, NostrWriteFailure.preparation);
      rethrow;
    }
    final signed = event;
    if (signed == null) {
      _observeWrite(sequence, NostrWriteFailure.preparation);
      return 0;
    }
    if (!await permitted()) return 0;
    final results = <NostrWriteFailure?>[];
    await Future.wait(
      _relays.map((relay) async {
        var rejected = false;
        var withheld = false;
        try {
          final ok = await relay.publish(
            signed,
            // TLS setup can outlive the route decision made before dialing.
            allowed: () async {
              withheld = !await permitted();
              return !withheld;
            },
            onRejected: () => rejected = true,
          );
          if (withheld) return;
          if (ok || rejected) confirmed?[relay] = ok;
          results.add(
            ok
                ? null
                : rejected
                ? NostrWriteFailure.rejected
                : NostrWriteFailure.unconfirmed,
          );
        } on TimeoutException {
          results.add(NostrWriteFailure.timeout);
        } catch (_) {
          results.add(NostrWriteFailure.transport);
        }
      }),
    );
    // Local cancellation is not an unconfirmed relay publication.
    if (results.isEmpty) return 0;
    final accepted = results.where((failure) => failure == null).length;
    _observeWrite(
      sequence,
      accepted > 0
          ? null
          : results.toSet().length == 1
          ? results.first
          : NostrWriteFailure.unconfirmed,
    );
    return accepted;
  }

  Completer<void>? _replies;
  Duration _nextWatch = Duration.zero;

  int _contactRevision = 0;
  int _endpointRevision = 0;

  /// Losing contact consent also stops group delivery on the open socket.
  void stopReplies() {
    _contactRevision++;
    _check++;
    _lastPermitted = false;
    for (final waiter in _waitingChunks.values) {
      waiter.complete(false);
    }
    _waitingChunks.clear();
    _endGroupWindow();
    stopEndpointReplies();
  }

  bool? _observedFallback;
  int _fallbackRevision = 0;

  /// Peer inventory only prompts a recheck. The mailbox connection still
  /// obtains its own fresh route and consent decisions before subscribing.
  /// Returns true only when an ordinary inbox also needs an early poll.
  bool observeFallback(bool permitted) {
    if (_closed || _observedFallback == permitted) return false;
    final previous = _observedFallback;
    _observedFallback = permitted;
    if (!permitted) {
      _fallbackRevision++;
      _check++;
      _lastPermitted = false;
      // Preserve text and receipts already fetched by ordinary polling.
      _stopSubscriptions();
    } else if (previous == false) {
      listenForOffers();
      return true;
    }
    return false;
  }

  void _stopSubscriptions() {
    stopEndpointReplies();
    _stopGroupWatches();
  }

  /// A P2P preference change only affects endpoint exchanges.
  void stopEndpointReplies() {
    _endpointRevision++;
    _renewOffers = false;
    _finishEndpointWatch();
  }

  void refreshEndpointPolicy() {
    stopEndpointReplies();
    listenForOffers();
  }

  void _finishEndpointWatch() {
    final active = _replies;
    if (active != null && !active.isCompleted) active.complete();
  }

  // Keep the latest offers live between ordinary inbox polls. Otherwise
  // a caller without a cached address can time out before we see its request.
  bool _listeningForOffers = false;
  bool _renewOffers = false;

  void _clearEndpointWatch() {
    _listeningForOffers = false;
    _replies = null;
    if (_renewOffers) {
      _renewOffers = false;
      listenForOffers();
    }
  }

  void listenForOffers() {
    final consent = allowEndpoints;
    final deliver = onEndpointReply;
    if (_closed || deviceRoute != null || consent == null || deliver == null) {
      return;
    }
    if (_replies != null) {
      // Policy changes and polls can overlap teardown or a watch started
      // between ticks. Recheck once after it closes, never stack sockets.
      _renewOffers = true;
      return;
    }
    final done = _replies = Completer<void>();
    _listeningForOffers = true;
    _watchMailbox(
      done,
      // Leave time for socket teardown before the 30-second poll.
      const Duration(seconds: 29),
      deliver,
      consent: () => consent().timeout(const Duration(seconds: 2)),
      clear: _clearEndpointWatch,
    );
  }

  // Both embedded workers must authorize the other device before either
  // can connect. Only the publisher asking for a reciprocal mesh address
  // needs this short window. Retries never extend it or stack subscriptions.
  void _watchReplies(WireEnvelope request) {
    final deliver = onEndpointReply;
    if (_closed ||
        deviceRoute != null ||
        deliver == null ||
        _replies != null ||
        _elapsed.elapsed < _nextWatch ||
        !_freshEndpoint(request)) {
      return;
    }
    final body = jsonDecode(request.body) as Map;
    if (body['r'] != 1 || !_targetsPeer(body['y'], me)) return;
    final done = _replies = Completer<void>();
    const window = Duration(seconds: 30);
    _nextWatch = _elapsed.elapsed + window;
    _watchMailbox(
      done,
      window,
      deliver,
      current: () => _freshEndpoint(request),
      consent: () => _endpointPermitted(request),
      clear: _clearEndpointWatch,
    );
  }

  Timer? _groupWindow;
  final _groupReplies = <NostrMailRelay, Completer<void>>{};
  final _groupAttempts = <NostrMailRelay, int>{};
  final _renewGroups = <NostrMailRelay, bool>{};
  final _refusedGroups = <(NostrMailRelay, String)>{};
  Duration _nextGroupWatch = Duration.zero;
  final _watchedGroups = <String>{};

  // The full ID and the intended recipient are validated by _mailId.
  static final _groupPrefix = RegExp(r'^(?:grpc:|grpa:)?grp:([0-9a-f]{64}):');

  // A committed snapshot can trigger a reciprocal snapshot and its receipt.
  // Avoid a full poll interval per leg. Only a new accepted group publication
  // starts a window. Chunks and retries cannot prolong it.
  void _watchGroupReplies(String id, Set<NostrMailRelay> recovered) {
    final deliver = onGroupReply;
    if (_closed || !groups || deviceRoute != null || deliver == null) return;
    final group = _groupPrefix.firstMatch(id)?.group(1);
    if (group == null) return;
    if (_groupWindow == null) {
      if (_elapsed.elapsed < _nextGroupWatch) return;
      _nextGroupWatch = _elapsed.elapsed + const Duration(minutes: 1);
      _groupWindow = Timer(const Duration(seconds: 30), _endGroupWindow);
    }
    if (_watchedGroups.length >= 16 && !_watchedGroups.contains(group)) return;
    _watchedGroups.add(group);
    for (final relay in _relays) {
      _watchGroupRelay(relay, deliver, recovered.contains(relay));
    }
  }

  void _stopGroupWatches() {
    _renewGroups.clear();
    _refusedGroups.clear();
    for (final done in _groupReplies.values) {
      if (!done.isCompleted) done.complete();
    }
  }

  void _endGroupWindow() {
    _groupWindow?.cancel();
    _groupWindow = null;
    _groupAttempts.clear();
    _watchedGroups.clear();
    _stopGroupWatches();
  }

  // One ordinary renewal. A final reconnect requires this relay to
  // explicitly reject then accept the very same queued frame in this window.
  // Never reopen a healthy socket or extend the original deadline.
  void _watchGroupRelay(
    NostrMailRelay relay,
    Future<void> Function(InboundMessage) deliver,
    bool recovered,
  ) {
    final attempts = _groupAttempts[relay] ?? 0;
    if (_closed || _groupWindow == null || attempts >= (recovered ? 3 : 2)) {
      return;
    }
    final active = _groupReplies[relay];
    if (active != null) {
      if (active.isCompleted) {
        _renewGroups[relay] = recovered || _renewGroups[relay] == true;
      }
      return;
    }
    _groupAttempts[relay] = attempts + 1;
    final done = _groupReplies[relay] = Completer<void>();
    _watchMailbox(
      done,
      null,
      deliver,
      groupRelay: relay,
      clear: () {
        _groupReplies.remove(relay);
        final retry = _renewGroups.remove(relay);
        if (retry != null) _watchGroupRelay(relay, deliver, retry);
      },
    );
  }

  void _watchMailbox(
    Completer<void> done,
    Duration? window,
    Future<void> Function(InboundMessage) deliver, {
    NostrMailRelay? groupRelay,
    bool Function()? current,
    Future<bool> Function()? consent,
    required void Function() clear,
  }) {
    void stop() {
      if (!done.isCompleted) done.complete();
    }

    final deadline = window == null ? null : Timer(window, stop);
    bool pending() =>
        !_closed && !done.isCompleted && (current?.call() ?? true);
    Future<bool> permitted() async =>
        pending() &&
        await _active() &&
        (consent == null || await consent()) &&
        pending();
    Future<void> watch(NostrMailRelay relay) async {
      try {
        await relay.watchReplies(
          _incoming,
          allowed: permitted,
          stop: done.future,
          receive: (id, blob) async {
            if (!pending() || _consumed.contains(id)) return;
            await _deliverRows(
              {id: blob},
              deliver,
              current: pending,
              groupReplies: groupRelay != null,
              allowDelivery: () async {
                if (await permitted()) return true;
                // A policy veto applies to the whole route. A stale
                // callback must not cancel a later subscription.
                if (groupRelay != null && pending()) _stopGroupWatches();
                stop();
                return false;
              },
            );
          },
        );
      } catch (_) {
        // Regular polling and other relays remain independent.
      }
    }

    unawaited(
      Future.wait(
        (groupRelay == null ? _relays : [groupRelay]).map(watch),
      ).whenComplete(() {
        deadline?.cancel();
        stop();
        clear();
      }),
    );
  }

  final _delivering = <String>{};
  // A slow file lookup cannot consume the next call's setup window.
  final _callLookup = _EndpointLookup();
  final _contentLookup = _EndpointLookup();

  Future<void> lookupCallEndpoints(
    Future<void> Function(InboundMessage) deliver, {
    required bool Function() callPending,
  }) => _lookupEndpoints(_callLookup, deliver, pending: callPending);

  /// A holder's address may already be available when the request lands.
  /// Only look for it for the locally published, still-live request.
  Future<void> lookupGroupContentEndpoints(
    Future<void> Function(InboundMessage) deliver, {
    required String frameId,
    required bool Function() pending,
    required Future<bool> Function() allowStream,
  }) => _lookupEndpoints(
    _contentLookup,
    deliver,
    pending: () =>
        groups &&
        _published.containsKey(
          '${WireKind.groupContentRequest.name}:$frameId',
        ) &&
        _requested.active(frameId) &&
        pending(),
    allowStream: allowStream,
  );

  /// A single head page leaves history and unrelated mail untouched.
  Future<void> _lookupEndpoints(
    _EndpointLookup lookup,
    Future<void> Function(InboundMessage) deliver, {
    required bool Function() pending,
    Future<bool> Function()? allowStream,
  }) async {
    final consent = allowEndpoints;
    if (consent == null ||
        _closed ||
        lookup.busy ||
        !pending() ||
        _elapsed.elapsed < lookup.next) {
      return;
    }
    final revision = _endpointRevision;
    bool current() => revision == _endpointRevision && pending();
    lookup.busy = true;
    lookup.next = _elapsed.elapsed + const Duration(seconds: 5);
    Future<bool> currentRoute() async {
      if (!current() || !await _active() || !current()) return false;
      return allowStream == null ||
          await allowStream().timeout(const Duration(seconds: 2));
    }

    Future<bool> permitted() async =>
        await currentRoute() &&
        await consent().timeout(const Duration(seconds: 2)) &&
        !_closed &&
        current();

    try {
      // Deliver each response as it arrives. A silent relay can otherwise
      // hold a working address until after the direct setup window.
      await Future.wait(
        _relays.map((relay) async {
          try {
            final rows = await relay.fetch(
              _incoming,
              allowed: permitted,
              latestOffers: true,
            );
            await _deliverRows(
              rows,
              deliver,
              current: current,
              allowDelivery: currentRoute,
            );
          } catch (_) {
            // Other relays and the normal mailbox poll remain independent.
          }
        }),
      );
    } finally {
      lookup.busy = false;
    }
  }

  Future<void> drain(Future<void> Function(InboundMessage) deliver) async {
    if (_reading || _closed) return;
    final contact = _contactRevision;
    final endpoint = _endpointRevision;
    bool current() => contact == _contactRevision;
    bool endpointsCurrent() => endpoint == _endpointRevision;
    Future<bool> permitted() async {
      if (!current() || !await _active() || !current()) return false;
      if (deviceRoute == null) return true;
      final fallback = _fallbackRevision;
      final consent = allowEndpoints;
      return consent != null &&
          endpointsCurrent() &&
          await consent().timeout(const Duration(seconds: 2)) &&
          fallback == _fallbackRevision &&
          endpointsCurrent();
    }

    _reading = true;
    try {
      var timeouts = 0, errors = 0;
      final batches = Stream.fromFutures(
        _relays.map((relay) async {
          try {
            return await relay.fetch(
              _incoming,
              latestOffers: deviceRoute != null,
              allowed: permitted,
            );
          } on TimeoutException {
            timeouts++;
          } on _SubscriptionStopped {
            // The local route decision changed during a device poll.
          } catch (_) {
            errors++;
          }
          return <String, Uint8List>{};
        }),
      );
      // Fetch concurrently but hand batches to the inbox one at a time,
      // in completion order. A stalled relay must not hold back the rest.
      // Even declined events get only one attempt per poll.
      final seen = <String>{};
      await for (final batch in batches) {
        final rows = {
          for (final row in batch.entries)
            if (seen.add(row.key)) row.key: row.value,
        };
        await _deliverRows(
          rows,
          deliver,
          current: current,
          mailbox: true,
          endpointsCurrent: endpointsCurrent,
        );
      }
      assert(() {
        onPollForTest?.call(seen.length, timeouts, errors);
        return true;
      }());
    } finally {
      _reading = false;
    }
  }

  Future<void> _deliverRows(
    Map<String, Uint8List> rows,
    Future<void> Function(InboundMessage) deliver, {
    required bool Function() current,
    bool Function()? endpointsCurrent,
    bool mailbox = false,
    bool groupReplies = false,
    Future<bool> Function()? allowDelivery,
  }) async {
    var deferOffers = false;
    for (final MapEntry(key: eventId, value: blob) in rows.entries) {
      if (_consumed.contains(eventId)) continue;
      if (!current()) return;
      try {
        final device = deviceRoute;
        final code = deviceCode;
        final Uint8List data;
        if (code != null) {
          if (blob.length > 16384 + 28) continue;
          data = await code.open(blob);
        } else {
          final opened = await crypto.open(blob: blob, ourCertVersion: 0);
          if (opened.verifiedSender != (device?.identity ?? peer) ||
              opened.endpointId != veilChatEndpointId ||
              !_sameBytes(opened.appId, chatAppIdFor(me))) {
            continue;
          }
          data = opened.data;
        }
        if (data.length > 16384) continue;
        final reply = WireEnvelope.decode(data);
        final offer = reply.kind == WireKind.p2pEndpoints;
        if (groupReplies) {
          if (device != null || !groups) continue;
          final id = switch (reply.kind) {
            WireKind.groupEntry || WireKind.groupEntryChunk => reply.frameId,
            WireKind.ack => reply.id,
            _ => null,
          };
          if (id == null ||
              !_watchedGroups.contains(_groupPrefix.firstMatch(id)?.group(1))) {
            continue;
          }
        } else if ((!mailbox || device != null) && !offer) {
          continue;
        }
        // Stale mailbox history must not trigger peer table reads.
        if (offer &&
            (deferOffers ||
                endpointsCurrent?.call() == false ||
                !_freshEndpoint(reply))) {
          continue;
        }
        // Check local consent again for each delivery. A live subscription
        // also renews the route decision before handing off each reply.
        // Outbound receipts go through their own send gate.
        if (_closed || !await accepted() || _closed) return;
        // An offer can initiate a dial. A direct session or relay may have
        // returned while a poll was waiting. Leave deferred offers unread
        // and keep processing already fetched chat and receipts.
        if (allowDelivery != null) {
          // Lookups and live watches also own cancellation of their work.
          if (!await allowDelivery().timeout(const Duration(seconds: 2))) {
            return;
          }
        } else if (offer) {
          deferOffers = true;
          if (!await _active()) continue;
          deferOffers = false;
        }
        if (_mailId(reply, sending: false)?.isNotEmpty != true ||
            !await _endpointPermitted(reply) ||
            _closed) {
          continue;
        }
        if (!current()) return;
        if (offer && endpointsCurrent?.call() == false) continue;
        // A normal poll and several relays can return the same event.
        if (_consumed.contains(eventId) || !_delivering.add(eventId)) continue;
        try {
          if (device != null) {
            if (!device.offer(reply.body)) continue;
          } else {
            var declined = false;
            await deliver(
              InboundMessage(
                src: peer,
                payload: data,
                provenance: SenderProvenance.signed,
                onDeclined: (_) => declined = true,
              ),
            );
            if (declined) continue;
          }
          _consumed.add(eventId);
          if (_replies != null && !_listeningForOffers && offer) {
            _finishEndpointWatch();
          }
          if (_consumed.length > 1024) _consumed.remove(_consumed.first);
        } finally {
          _delivering.remove(eventId);
        }
      } catch (_) {
        // A failed open cannot consume another event or acknowledge it.
      }
    }
  }
}

class _EndpointLookup {
  Duration next = Duration.zero;
  bool busy = false;
}
