import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/serve_source.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/kv_log_store.dart';
import 'package:xveil/data/storage/multi_space_store.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/data/transport/content_stream_credit.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/call_signal.dart';
import 'package:xveil/domain/content_manifest.dart';
import 'package:xveil/domain/group_content.dart';
import 'package:xveil/domain/p2p_policy.dart';
import 'package:xveil/domain/peer_authorization.dart';
import 'package:xveil/domain/roster.dart';
import 'package:xveil/domain/space_public_feed_transport.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/multi_identity_session.dart';
import 'package:xveil/state/ratchet_persistence.dart';

import 'support/clock_stand_cases.dart';
import 'support/fake_multi_space.dart';

NodeId _id(int s) => NodeId(Uint8List.fromList(List.filled(32, s)));

class _HeldReofferRatchet extends Fake implements RatchetPersistence {
  final entered = Completer<void>(), release = Completer<void>();

  @override
  bool get degraded => false;

  @override
  Future<void> reserveBeforePublish(NodeId peer) async {
    if (!entered.isCompleted) entered.complete();
    await release.future;
  }

  @override
  Future<int> flush({String why = 'unknown', bool now = false}) async => 0;

  @override
  Future<int> close() async => 0;
}

Uint8List _rnd(int n, int seed) {
  final r = Random(seed);
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

/// Whether any run of at least 512 bytes of [needle] appears in [haystack] —
/// "did any of that file's bytes go out on this wire". Anchored on four bytes
/// so the scan stays linear; [needle] is random, so a false anchor is a
/// one-in-four-billion event per offset.
bool _containsSlice(Uint8List haystack, Uint8List needle) {
  const run = 512;
  if (needle.length < run || haystack.length < run) return false;
  for (var at = 0; at + run <= needle.length; at += run) {
    for (var start = 0; start + run <= haystack.length; start++) {
      if (haystack[start] != needle[at] ||
          haystack[start + 1] != needle[at + 1] ||
          haystack[start + 2] != needle[at + 2] ||
          haystack[start + 3] != needle[at + 3]) {
        continue;
      }
      var same = true;
      for (var i = 4; i < run; i++) {
        if (haystack[start + i] != needle[at + i]) {
          same = false;
          break;
        }
      }
      if (same) return true;
    }
  }
  return false;
}

/// In-memory byte channel (one direction of a pipe): writes append, reads drain
/// (await on empty), EOF when the writer closes.
class _Chan {
  _Chan({this.limit, this.onQueueBytes});
  final int? limit;
  final void Function(int)? onQueueBytes;
  final _buf = BytesBuilder(copy: false);
  int _len = 0;
  bool _closed = false;
  Completer<void>? _waiter;

  void add(Uint8List d) {
    if (limit != null && _len + d.length > limit!) {
      throw StateError('bounded receive queue overflow');
    }
    _buf.add(d);
    _len += d.length;
    onQueueBytes?.call(_len);
    _wake();
  }

  void close() {
    _closed = true;
    _wake();
  }

  void _wake() {
    final w = _waiter;
    _waiter = null;
    w?.complete();
  }

  Future<Uint8List> take(int maxBytes) async {
    while (_len == 0 && !_closed) {
      await (_waiter = Completer<void>()).future;
    }
    if (_len == 0 && _closed) return Uint8List(0); // EOF
    final all = _buf.takeBytes();
    _len = 0;
    if (all.length <= maxBytes) return all;
    _buf.add(Uint8List.sublistView(all, maxBytes)); // carry the remainder
    _len = all.length - maxBytes;
    return Uint8List.sublistView(all, 0, maxBytes);
  }
}

class _PipeEnd implements ReliableStream {
  _PipeEnd(this._w, this._r);
  final _Chan _w; // I write here (peer reads)
  final _Chan _r; // I read here
  @override
  Future<void> write(Uint8List data) async => _w.add(data);
  @override
  Future<Uint8List> read({int maxBytes = 65536}) => _r.take(maxBytes);
  @override
  Future<void> close() async => _w.close();
  @override
  Future<void> abort() async {
    _w.close();
    _r.close();
  }
}

/// Native open/write may resolve while the transport handshake is pending.
/// No request bytes reach the server until that handshake completes.
class _ConnectionGateStream implements ConnectionAwareReliableStream {
  _ConnectionGateStream(this.inner, Duration? delay) {
    if (delay != null) {
      timer = Timer(delay, () async {
        connected = true;
        for (final bytes in pending) {
          await inner.write(bytes);
        }
        pending.clear();
      });
    }
  }
  final ReliableStream inner;
  final pending = <Uint8List>[];
  Timer? timer;
  bool connected = false, ended = false;
  @override
  bool get isConnected {
    if (ended) throw StateError('stream ended');
    return connected;
  }

  @override
  Future<void> write(Uint8List data) async {
    if (ended) throw StateError('stream ended');
    if (connected) {
      await inner.write(data);
    } else {
      pending.add(Uint8List.fromList(data));
    }
  }

  @override
  Future<Uint8List> read({int maxBytes = 65536}) =>
      inner.read(maxBytes: maxBytes);
  @override
  Future<void> close() => abort();
  @override
  Future<void> abort() async {
    ended = true;
    timer?.cancel();
    pending.clear();
    await inner.abort();
  }
}

/// Model the old offset parser without sharing the new credit implementation:
/// any marked offset is an ordinary huge positive offset, clamped to EOF.
/// Replace it with another unmarked huge offset for the current test server.
class _LegacyOffsetParser implements ReliableStream {
  _LegacyOffsetParser(this.inner, this.onMarkedRequest);
  final ReliableStream inner;
  final void Function() onMarkedRequest;
  int readBytes = 0;
  bool marked = false;
  @override
  Future<Uint8List> read({int maxBytes = 65536}) async {
    final data = Uint8List.fromList(await inner.read(maxBytes: maxBytes));
    for (var i = 0; i < data.length; i++) {
      final at = readBytes + i;
      if (at == 32 && data[i] & 0x40 != 0) {
        marked = true;
        onMarkedRequest();
      }
      if (marked && at >= 32 && at < 40) data[i] = at == 32 ? 0x3f : 0xff;
    }
    readBytes += data.length;
    return data;
  }

  @override
  Future<void> write(Uint8List data) => inner.write(data);
  @override
  Future<void> close() => inner.close();
  @override
  Future<void> abort() => inner.abort();
}

/// Test fault: after [passBytes] bytes written by this endpoint, the write side
/// turns into a blackhole. Writes still resolve (like a lower layer accepting
/// cells into a dead path), but the peer receives no more bytes and no EOF.
class _BlackholeWriteStream implements ReliableStream {
  _BlackholeWriteStream(
    this._inner, {
    required this.passBytes,
    this.closeOnCut = false,
    this.onCut,
  });

  final ReliableStream _inner;
  final int passBytes;
  final bool closeOnCut;
  final void Function()? onCut;
  int _written = 0;
  bool _blackholed = false;

  @override
  Future<void> write(Uint8List data) async {
    if (_blackholed) return;
    final remaining = passBytes - _written;
    if (remaining <= 0) {
      await _cut();
      return;
    }
    if (data.length <= remaining) {
      _written += data.length;
      await _inner.write(data);
      return;
    }
    await _inner.write(Uint8List.sublistView(data, 0, remaining));
    _written += remaining;
    await _cut();
  }

  Future<void> _cut() async {
    _blackholed = true;
    onCut?.call();
    if (closeOnCut) await _inner.close();
  }

  @override
  Future<Uint8List> read({int maxBytes = 65536}) =>
      _inner.read(maxBytes: maxBytes);

  @override
  Future<void> close() async {
    if (_blackholed) return;
    await _inner.close();
  }

  @override
  Future<void> abort() => _inner.abort();
}

class _CloseOnWriteStream implements ReliableStream {
  _CloseOnWriteStream(this._inner, {this.beforeClose});

  final ReliableStream _inner;
  final Future<void> Function()? beforeClose;
  bool _closed = false;

  @override
  Future<void> write(Uint8List data) async {
    if (_closed) return;
    _closed = true;
    await beforeClose?.call();
    await _inner.close();
  }

  @override
  Future<Uint8List> read({int maxBytes = 65536}) =>
      _inner.read(maxBytes: maxBytes);

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _inner.close();
  }

  @override
  Future<void> abort() async {
    if (_closed) return;
    _closed = true;
    await _inner.abort();
  }
}

/// Records every byte this endpoint WRITES.
///
/// For the stream serve, "what did the sender put on the wire" is the only
/// assertion that means anything: a receiver checks incoming pieces against
/// the manifest it holds and would drop a swapped file's bytes by itself.
/// That protects the receiver. It does nothing for the person whose file was
/// read off disk, and a peer that simply keeps what it is sent drops nothing.
class _RecordingStream implements ReliableStream {
  _RecordingStream(this._inner, this._written);

  final ReliableStream _inner;
  final BytesBuilder _written;

  @override
  Future<void> write(Uint8List data) {
    _written.add(Uint8List.fromList(data));
    return _inner.write(data);
  }

  @override
  Future<Uint8List> read({int maxBytes = 65536}) =>
      _inner.read(maxBytes: maxBytes);
  @override
  Future<void> close() => _inner.close();
  @override
  Future<void> abort() => _inner.abort();
}

class _TimeoutCreditStream implements ReliableStream {
  _TimeoutCreditStream(this._inner, this.onCreditTimeout);

  final ReliableStream _inner;
  final void Function() onCreditTimeout;

  @override
  Future<void> write(Uint8List data) async {
    if (data.length == 8) {
      onCreditTimeout();
      throw TimeoutException('test credit write timed out');
    }
    await _inner.write(data);
  }

  @override
  Future<Uint8List> read({int maxBytes = 65536}) =>
      _inner.read(maxBytes: maxBytes);
  @override
  Future<void> close() => _inner.close();
  @override
  Future<void> abort() => _inner.abort();
}

class _OnCloseStream implements ReliableStream {
  _OnCloseStream(this._inner, {required this.onClose});

  final ReliableStream _inner;
  final void Function() onClose;
  bool _closed = false;

  @override
  Future<void> write(Uint8List data) => _inner.write(data);

  @override
  Future<Uint8List> read({int maxBytes = 65536}) =>
      _inner.read(maxBytes: maxBytes);

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    onClose();
    await _inner.close();
  }

  @override
  Future<void> abort() async {
    if (_closed) return;
    _closed = true;
    onClose();
    await _inner.abort();
  }
}

class _HeldCloseStream implements ReliableStream {
  _HeldCloseStream(this._inner);

  final ReliableStream _inner;
  final closing = Completer<void>();
  final release = Completer<void>();
  int aborts = 0;

  @override
  Future<void> write(Uint8List data) => _inner.write(data);

  @override
  Future<Uint8List> read({int maxBytes = 65536}) =>
      _inner.read(maxBytes: maxBytes);

  @override
  Future<void> close() async {
    closing.complete();
    await release.future;
    await _inner.close();
  }

  @override
  Future<void> abort() async {
    aborts++;
    await _inner.abort();
  }
}

class _HeldAbortStream extends _HeldCloseStream {
  _HeldAbortStream(super.inner);

  final abortEntered = Completer<void>();
  final releaseAbort = Completer<void>();

  @override
  Future<void> abort() async {
    if (!abortEntered.isCompleted) abortEntered.complete();
    await releaseAbort.future;
    await super.abort();
  }
}

class _GateWriteStream implements ReliableStream {
  _GateWriteStream(
    this._inner, {
    required this.chunkBytes,
    required this.onBlocked,
    this.passBytes = 1,
  });

  final ReliableStream _inner;
  final int chunkBytes;
  final int passBytes;
  final void Function(_GateWriteStream stream) onBlocked;
  final Completer<void> _release = Completer<void>();
  int _written = 0;
  bool _blocked = false;
  bool aborted = false;

  void release() {
    if (!_release.isCompleted) _release.complete();
  }

  @override
  Future<void> write(Uint8List data) async {
    var off = 0;
    while (off < data.length) {
      final end = min(off + chunkBytes, data.length);
      await _inner.write(Uint8List.sublistView(data, off, end));
      _written += end - off;
      if (!_blocked && _written >= passBytes) {
        _blocked = true;
        onBlocked(this);
        await _release.future;
      }
      off = end;
    }
  }

  @override
  Future<Uint8List> read({int maxBytes = 65536}) =>
      _inner.read(maxBytes: maxBytes);

  @override
  Future<void> close() => _inner.close();
  @override
  Future<void> abort() async {
    aborted = true;
    release();
    await _inner.abort();
  }
}

/// Datagram + reliable-stream loopback link between two peers.
class _StreamLink
    implements
        VeilTransport,
        NetworkPathRevision,
        StreamTransport,
        P2PStreamTransport,
        PeerDeviceAuthorizationHandle {
  _StreamLink(this._me);
  @override
  int networkChangeGeneration = 0;
  bool deviceProofActive = true;
  bool refuseDeviceProofCheck = false;
  @override
  bool peerDeviceProofAllowed(Uint8List identity, Uint8List device) {
    if (refuseDeviceProofCheck) {
      throw StateError('fixture verifier unavailable');
    }
    return deviceProofActive;
  }

  final NodeId _me;
  NodeId get nodeIdSync => _me;
  final _in = StreamController<InboundMessage>.broadcast();
  _StreamLink? peer;
  final routes = <String, _StreamLink>{};
  final sentPayloads = <Uint8List>[];
  final sentTo = <String>[];
  Future<void> Function(Uint8List payload)? beforeSend;
  bool holdReoffers = false;
  bool dropAckFrames = false;
  bool dropPieceChunks = false;
  final heldReoffers = <({InboundMessage message, _StreamLink receiver})>[];

  void releaseReoffers() {
    final held = heldReoffers.toList();
    heldReoffers.clear();
    holdReoffers = false;
    for (final item in held) {
      item.receiver._in.add(item.message);
    }
  }

  final _accepts =
      <({ReliableStream stream, NodeId src, SenderProvenance provenance})>[];
  final _p2pAccepts =
      <({ReliableStream stream, NodeId src, SenderProvenance provenance})>[];
  final acceptStreamWrappers =
      <ReliableStream Function(ReliableStream stream)>[];
  ReliableStream Function(ReliableStream stream)? wrapAcceptedP2P;
  final openStreamWrappers = <ReliableStream Function(ReliableStream stream)>[];
  final openStreamDelays = <String, Duration>{};
  Future<void> Function(NodeId peer)? beforeStreamOpen;
  final openStreamAttemptsByPeer = <String, int>{};
  int openStreamFailures = 0;
  int openStreamAttemptCount = 0;
  int openedStreamCount = 0;
  int p2pOpenStreamAttemptCount = 0;
  int p2pOpenedStreamCount = 0;
  Future<void> Function()? beforeP2POpen;
  BytesBuilder? directWrites;
  int localP2PStreamCloses = 0;

  /// What this node knows about the initiator of a DIRECT stream open. Both of
  /// veil's open paths authenticate today, so the honest default is
  /// [SenderProvenance.sessionPeer]; a test lowers it to model an open that
  /// proves nothing about the name it arrives under.
  SenderProvenance p2pOpenProvenance = SenderProvenance.sessionPeer;

  /// The id an ANONYMOUS open arrives under at the peer. Null = this node's
  /// own id; production names the opener's DEVICE, which for an identity
  /// with its own device key is not the identity.
  NodeId? anonStreamSrc;
  NodeId? p2pStreamSrc;

  /// The device this node's frames prove they came from, as the node reports
  /// it on inbound messages (`InboundMessage.srcDevice`).
  NodeId? srcDevice;
  int? receiveQueueLimit;
  int receiveQueuePeak = 0;
  int localStreamCloses = 0;
  int activeAnonymousAccepts = 0;
  int maxConcurrentAnonymousAccepts = 0;
  int activeP2PAccepts = 0;
  int maxConcurrentP2PAccepts = 0;
  Future<void> Function()? beforeAnonymousAccept;
  Future<void> Function()? beforeP2PAccept;
  final List<String> warmedPeers = [];
  Completer<void>? _acceptWaiter;
  Completer<void>? _p2pAcceptWaiter;

  @override
  Future<NodeId> nodeId() async => _me;
  @override
  Stream<InboundMessage> messages() => _in.stream;
  @override
  Future<void> send(
    NodeId dst,
    Uint8List payload, {
    bool anonymous = false,
  }) async {
    sentPayloads.add(Uint8List.fromList(payload));
    sentTo.add(dst.hex);
    final gate = beforeSend;
    if (gate != null) await gate(payload);
    final receiver = routes[dst.hex] ?? peer;
    final message = InboundMessage(
      src: _me,
      payload: payload,
      provenance: SenderProvenance.sessionPeer,
      srcDevice: srcDevice,
    );
    if (receiver == null) return;
    if (dropAckFrames && WireEnvelope.decode(payload).kind == WireKind.ack) {
      return;
    }
    if (dropPieceChunks &&
        WireEnvelope.decode(payload).kind == WireKind.pieceChunk) {
      return;
    }
    if (holdReoffers &&
        WireEnvelope.decode(payload).kind == WireKind.contentReoffer) {
      heldReoffers.add((message: message, receiver: receiver));
      return;
    }
    receiver._in.add(message);
  }

  @override
  Future<void> sendWithReply(NodeId dst, Uint8List payload) =>
      send(dst, payload);
  @override
  Future<void> sendReply(int replyId, Uint8List payload) async {}
  @override
  Stream<int> sessionCount() => Stream.value(1);
  List<PeerInfo> activePeers = const [];
  @override
  Future<List<PeerInfo>> peers() async => activePeers;
  @override
  Future<void> dispose() async => _in.close();

  @override
  Future<void> warmStreamPeer(NodeId dst) async {
    warmedPeers.add(dst.hex);
  }

  @override
  Future<ReliableStream?> openStream(NodeId dst) async {
    openStreamAttemptCount++;
    openStreamAttemptsByPeer.update(dst.hex, (n) => n + 1, ifAbsent: () => 1);
    final prepare = beforeStreamOpen;
    if (prepare != null) await prepare(dst);
    final delay = openStreamDelays[dst.hex];
    if (delay != null) await Future<void>.delayed(delay);
    if (openStreamFailures > 0) {
      openStreamFailures--;
      return null;
    }
    final p = routes[dst.hex] ?? peer;
    if (p == null) return null;
    openedStreamCount++;
    final aToB = _Chan(
      limit: p.receiveQueueLimit,
      onQueueBytes: (n) => p.receiveQueuePeak = max(n, p.receiveQueuePeak),
    );
    final bToA = _Chan(
      limit: receiveQueueLimit,
      onQueueBytes: (n) => receiveQueuePeak = max(n, receiveQueuePeak),
    );
    ReliableStream peerStream = _PipeEnd(bToA, aToB);
    if (p.acceptStreamWrappers.isNotEmpty) {
      peerStream = p.acceptStreamWrappers.removeAt(0)(peerStream);
    }
    // Peer accepts the B-end; I keep the A-end.
    p._accepts.add((
      stream: peerStream,
      src: anonStreamSrc ?? _me,
      // Anonymous lane: claimed by construction, as in production.
      provenance: SenderProvenance.claimed,
    ));
    final w = p._acceptWaiter;
    p._acceptWaiter = null;
    w?.complete();
    final local = _OnCloseStream(
      _PipeEnd(aToB, bToA),
      onClose: () => localStreamCloses++,
    );
    return openStreamWrappers.isEmpty
        ? local
        : openStreamWrappers.removeAt(0)(local);
  }

  @override
  Future<ReliableStream?> openP2PStream(NodeId dst) async {
    p2pOpenStreamAttemptCount++;
    final prepare = beforeP2POpen;
    if (prepare != null) await prepare();
    final p = routes[dst.hex] ?? peer;
    if (p == null) return null;
    p2pOpenedStreamCount++;
    final aToB = _Chan(
      limit: p.receiveQueueLimit,
      onQueueBytes: (n) => p.receiveQueuePeak = max(n, p.receiveQueuePeak),
    );
    final bToA = _Chan(
      limit: receiveQueueLimit,
      onQueueBytes: (n) => receiveQueuePeak = max(n, receiveQueuePeak),
    );
    ReliableStream peerStream = _PipeEnd(bToA, aToB);
    if (p.acceptStreamWrappers.isNotEmpty) {
      peerStream = p.acceptStreamWrappers.removeAt(0)(peerStream);
    }
    p._p2pAccepts.add((
      stream: p.wrapAcceptedP2P?.call(peerStream) ?? peerStream,
      src: p2pStreamSrc ?? _me,
      // A direct open IS authenticated in production (remote APP_OPEN rides
      // the OVL1 session it was read from), so an honest fake says so. The
      // ACCEPTING side owns the knob because in production the accepting node
      // is the one that decides what it knows (audit X/V-01).
      provenance: p.p2pOpenProvenance,
    ));
    final w = p._p2pAcceptWaiter;
    p._p2pAcceptWaiter = null;
    w?.complete();
    final local = _OnCloseStream(
      _PipeEnd(aToB, bToA),
      onClose: () => localP2PStreamCloses++,
    );
    final recording = directWrites;
    return recording == null ? local : _RecordingStream(local, recording);
  }

  @override
  Future<({ReliableStream stream, NodeId src, SenderProvenance provenance})?>
  acceptStream({Duration timeout = const Duration(seconds: 2)}) async {
    activeAnonymousAccepts++;
    if (activeAnonymousAccepts > maxConcurrentAnonymousAccepts) {
      maxConcurrentAnonymousAccepts = activeAnonymousAccepts;
    }
    try {
      final beforeAccept = beforeAnonymousAccept;
      if (beforeAccept != null) await beforeAccept();
      if (_accepts.isEmpty) {
        try {
          await (_acceptWaiter = Completer<void>()).future.timeout(timeout);
        } catch (_) {
          return null; // timed out
        }
      }
      return _accepts.isEmpty ? null : _accepts.removeAt(0);
    } finally {
      activeAnonymousAccepts--;
    }
  }

  @override
  Future<({ReliableStream stream, NodeId src, SenderProvenance provenance})?>
  acceptP2PStream({
    Duration timeout = const Duration(milliseconds: 250),
  }) async {
    activeP2PAccepts++;
    maxConcurrentP2PAccepts = max(maxConcurrentP2PAccepts, activeP2PAccepts);
    try {
      final beforeAccept = beforeP2PAccept;
      if (beforeAccept != null) await beforeAccept();
      if (_p2pAccepts.isEmpty) {
        try {
          await (_p2pAcceptWaiter = Completer<void>()).future.timeout(timeout);
        } catch (_) {
          return null;
        }
      }
      return _p2pAccepts.isEmpty ? null : _p2pAccepts.removeAt(0);
    } finally {
      activeP2PAccepts--;
    }
  }
}

class _RealtimeStreamLink extends _StreamLink
    implements RealtimeInboundTransport {
  _RealtimeStreamLink(super.me);
  final realtimeInbound = StreamController<InboundMessage>.broadcast();
  @override
  Stream<InboundMessage> realtimeMessages() => realtimeInbound.stream;
  @override
  Future<void> dispose() async {
    await realtimeInbound.close();
    await super.dispose();
  }
}

bool _sameBytes(Uint8List x, Uint8List y) {
  if (x.length != y.length) return false;
  for (var i = 0; i < x.length; i++) {
    if (x[i] != y[i]) return false;
  }
  return true;
}

SpaceOpener _mem() {
  final s = FakeKvLogStore();
  return ({required password, required bool create}) => s;
}

class _ServeRecordReadFailure extends HiddenVolumeStorage {
  _ServeRecordReadFailure() : super(_mem());

  String? unreadableKey;

  @override
  Future<String?> getSetting(String key) async {
    if (key == unreadableKey) {
      throw const FileSystemException('cannot read external source record');
    }
    return super.getSetting(key);
  }
}

class _DownloadManifestWriteStorage extends HiddenVolumeStorage {
  _DownloadManifestWriteStorage() : super(_mem());

  Future<void> Function(String id)? beforeWrite;

  @override
  Future<void> storeFile(
    String id,
    Uint8List bytes, {
    String? name,
    List<String> retireHints = const [],
  }) async {
    await beforeWrite?.call(id);
    await super.storeFile(id, bytes, name: name, retireHints: retireHints);
  }
}

class _HistoryGateStorage extends HiddenVolumeStorage {
  _HistoryGateStorage() : super(_mem());
  String? heldConversation;
  final entered = Completer<void>();
  final release = Completer<void>();
  final scanned = <String>[];
  @override
  Future<List<Message>> loadMessages(
    String conversationId, {
    int? limit,
  }) async {
    scanned.add(conversationId);
    if (conversationId == heldConversation) {
      if (!entered.isCompleted) entered.complete();
      await release.future;
    }
    return super.loadMessages(conversationId, limit: limit);
  }
}

class _ContactReadGateStorage extends HiddenVolumeStorage {
  _ContactReadGateStorage() : super(_mem());
  NodeId? heldPeer;
  bool holdSources = false;
  int inventoryReads = 0;
  @override
  Future<List<NodeId>> incomingContentSourcePeers(String cid) async {
    if (holdSources) inventoryReads++;
    if (holdSources) {
      if (!entered.isCompleted) entered.complete();
      await release.future;
    }
    return super.incomingContentSourcePeers(cid);
  }

  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<Contact?> getContact(NodeId peer) async {
    if (peer == heldPeer) {
      if (!entered.isCompleted) entered.complete();
      await release.future;
    }
    return super.getContact(peer);
  }
}

class _ManifestReadGateStorage extends HiddenVolumeStorage {
  _ManifestReadGateStorage() : super(_mem());
  String? heldId;
  int reads = 0;
  final entered = Completer<void>();
  final release = Completer<void>();
  @override
  Future<Uint8List?> loadFile(String fileId, {int? maxBytes}) async {
    if (fileId == heldId) {
      reads++;
      if (!entered.isCompleted) entered.complete();
      await release.future;
    }
    return super.loadFile(fileId, maxBytes: maxBytes);
  }
}

void main() {
  late NodeId a, b;
  late _StreamLink tA, tB;
  late HiddenVolumeStorage sA, sB;
  late MessagingService mA, mB;

  setUp(() async {
    a = _id(1);
    b = _id(2);
    tA = _StreamLink(a);
    tB = _StreamLink(b);
    tA.peer = tB;
    tB.peer = tA;
    sA = HiddenVolumeStorage(_mem());
    sB = HiddenVolumeStorage(_mem());
    await sA.open(password: 'a', createIfMissing: true);
    await sB.open(password: 'b', createIfMissing: true);
    mA = MessagingService(
      tA,
      sA,
      contentPacing: Duration.zero,
      plainFileStream: true,
    )..start();
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
    )..start();
    await sA.upsertContact(Contact(nodeId: b, status: ContactStatus.accepted));
    await sB.upsertContact(Contact(nodeId: a, status: ContactStatus.accepted));
  });
  tearDown(() async {
    await mA.dispose();
    await mB.dispose();
  });

  Future<String> advertiseFromA(
    Uint8List data, {
    String name = 'movie.bin',
  }) async {
    final cid = ContentManifest.fromBytes(name, data).contentId;
    await mB.setFileDownloadPolicy(
      mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
    );
    await mA.sendFileStreaming(
      b,
      name,
      data.length,
      (o, l) async => Uint8List.sublistView(data, o, o + l),
      close: () async {},
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    return cid;
  }

  for (final offset in clockStandOffsets) {
    test('datagram serving retains live interest at ${offset}s', () async {
      final base = DateTime.now();
      var wall = base;
      var elapsed = base;
      await mA.dispose();
      mA = MessagingService(
        tA,
        sA,
        now: () => wall,
        retryNow: () => elapsed,
        contentPacing: Duration.zero,
        contentServeBatch: 1,
      )..start();
      tA.peer = null;
      // Use distinct files for the live and truly abandoned serve.
      for (final abandoned in [false, true]) {
        final data = _rnd(16000, abandoned ? 82 : 81);
        final name = abandoned ? 'abandoned.bin' : 'live.bin';
        final cid = await mA.sendContent(b, data, name);
        final manifest = tA.sentPayloads
            .map(WireEnvelope.decode)
            .where((env) => env.kind == WireKind.contentManifest)
            .map((env) => ContentManifest.fromJson(jsonDecode(env.body)))
            .whereType<ContentManifest>()
            .firstWhere((manifest) => manifest.contentId == cid);
        expect(manifest.chunkCount(0), greaterThan(1));
        final entered = Completer<void>();
        final release = Completer<void>();
        var sent = 0;
        tA.beforeSend = (payload) async {
          if (WireEnvelope.decode(payload).kind != WireKind.pieceChunk) return;
          sent++;
          if (!entered.isCompleted) {
            entered.complete();
            await release.future;
          }
        };
        Future<void> ask() => mA.deliverInbound(
          InboundMessage(
            src: b,
            payload: pieceRequestEnvelope(
              contentId: cid,
              indices: [0],
            ).encode(),
            provenance: SenderProvenance.sessionPeer,
          ),
        );
        try {
          await ask();
          await entered.future.timeout(const Duration(seconds: 2));
          final start = elapsed;
          if (abandoned) {
            elapsed = start.add(const Duration(seconds: 51));
            wall = elapsed.subtract(Duration(seconds: offset));
          } else {
            // Refresh interest shortly before the original 50-second timeout.
            elapsed = start.add(const Duration(seconds: 45));
            wall = elapsed.add(Duration(seconds: offset));
            await ask();
            elapsed = start.add(const Duration(seconds: 90));
            wall = elapsed.subtract(Duration(seconds: offset));
          }
          release.complete();
          if (!abandoned) {
            for (var i = 0; i < 200 && sent < manifest.chunkCount(0); i++) {
              await Future<void>.delayed(const Duration(milliseconds: 5));
            }
            expect(sent, manifest.chunkCount(0));
          } else {
            await Future<void>.delayed(const Duration(milliseconds: 50));
            expect(sent, 1);
          }
        } finally {
          if (!release.isCompleted) release.complete();
          tA.beforeSend = null;
        }
      }
    });
  }

  test(
    'linked datagram pulls require an exact live grant and authenticated membership',
    () async {
      final sibling = _id(3);
      final owner = _id(4);
      final other = _id(5);
      final data = _rnd(12719, 97);
      final cid = await mA.registerGroupContent(data, name: 'mirror.bin');
      expect(cid, ContentManifest.fromBytes('mirror.bin', data).contentId);
      final stored = await sA.loadFile('mf:$cid');
      final manifest = ContentManifest.fromJson(
        jsonDecode(utf8.decode(stored!)),
      )!;
      expect(manifest.chunkBytes, 4096);
      expect(manifest.chunkCount(0), 4);
      final different = await mA.registerGroupContent(
        _rnd(128, 98),
        name: 'other.bin',
      );
      var linked = true;
      mA.isOwnDevice = (id) async => id == owner || (id == sibling && linked);
      Future<void> ask(
        NodeId recipient,
        String content, {
        bool signed = true,
      }) => mA.deliverInbound(
        InboundMessage(
          src: owner,
          srcDevice: recipient,
          payload: pieceRequestEnvelope(
            contentId: content,
            indices: [0],
          ).encode(),
          provenance: signed
              ? SenderProvenance.signed
              : SenderProvenance.claimed,
        ),
      );
      List<String> destinations() => [
        for (var i = 0; i < tA.sentPayloads.length; i++)
          if (WireEnvelope.decode(tA.sentPayloads[i]).kind ==
              WireKind.pieceChunk)
            tA.sentTo[i],
      ];
      await ask(sibling, cid);
      expect(destinations(), isEmpty);
      mA.grantGroupContentServe(sibling, cid);
      mA.grantGroupContentServe(other, cid);
      await ask(sibling, different);
      await ask(other, cid);
      await ask(sibling, cid, signed: false);
      linked = false;
      await ask(sibling, cid);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(destinations(), isEmpty);
      linked = true;
      await ask(sibling, cid);
      for (var i = 0; i < 100 && destinations().length < 4; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(destinations(), List.filled(4, sibling.hex));
      final chunks =
          tA.sentPayloads
              .map((payload) => WireEnvelope.decode(payload))
              .where((frame) => frame.kind == WireKind.pieceChunk)
              .map((frame) => parsePieceChunk(frame.body))
              .toList()
            ..sort((a, b) => a.chunkIndex.compareTo(b.chunkIndex));
      expect(chunks.map((part) => part.chunkCount), everyElement(4));
      expect(chunks.expand((part) => part.data), orderedEquals(data));
    },
  );

  test('concurrent datagram recipients retain the second request', () async {
    final c = _id(3);
    await sA.upsertContact(Contact(nodeId: c, status: ContactStatus.accepted));
    final data = _rnd(48000, 97);
    final cid = await advertiseFromA(data, name: 'shared.bin');
    await mA.sendContent(c, data, 'shared.bin');
    final gate = Completer<void>();
    final entered = Completer<void>();
    tA.beforeSend = (payload) async {
      if (WireEnvelope.decode(payload).kind == WireKind.pieceChunk) {
        if (!entered.isCompleted) entered.complete();
        await gate.future;
      }
    };
    Future<void> ask(NodeId peer) => mA.deliverInbound(
      InboundMessage(
        src: peer,
        payload: pieceRequestEnvelope(contentId: cid, indices: [0]).encode(),
        provenance: SenderProvenance.sessionPeer,
      ),
    );
    int sent(NodeId peer) => [
      for (var i = 0; i < tA.sentPayloads.length; i++)
        if (tA.sentTo[i] == peer.hex &&
            WireEnvelope.decode(tA.sentPayloads[i]).kind == WireKind.pieceChunk)
          i,
    ].length;
    try {
      await ask(b);
      await entered.future.timeout(const Duration(seconds: 3));
      await ask(c);
      expect(sent(c), 0);
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(sent(b), greaterThan(0));
      expect(sent(c), greaterThan(0));
    } finally {
      if (!gate.isCompleted) gate.complete();
    }
  });
  test('cold datagram requests share manifest restoration', () async {
    await mA.dispose();
    await sA.close();
    final storage = _ManifestReadGateStorage();
    sA = storage;
    await sA.open(password: 'a', createIfMissing: true);
    mA = MessagingService(tA, sA, contentPacing: Duration.zero)..start();
    await sA.upsertContact(Contact(nodeId: b, status: ContactStatus.accepted));
    await mB.setFileDownloadPolicy(
      mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
    );
    final cid = await mA.sendContent(b, _rnd(48000, 99), 'persisted.bin');
    await mA.dispose();
    mA = MessagingService(tA, sA, contentPacing: Duration.zero)..start();
    storage.heldId = 'mf:$cid';
    Future<void> ask() => mA.deliverInbound(
      InboundMessage(
        src: b,
        payload: pieceRequestEnvelope(contentId: cid, indices: [0]).encode(),
        provenance: SenderProvenance.sessionPeer,
      ),
    );
    try {
      await ask();
      await storage.entered.future.timeout(const Duration(seconds: 3));
      await ask();
      await ask();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(storage.reads, 1);
      expect(storage.release.isCompleted, isFalse);
      storage.release.complete();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(
        tA.sentPayloads.any(
          (p) => WireEnvelope.decode(p).kind == WireKind.pieceChunk,
        ),
        isTrue,
      );
    } finally {
      if (!storage.release.isCompleted) storage.release.complete();
    }
  });

  test('stalled initial outgoing hash retires on service disposal', () async {
    final gate = Completer<void>();
    final entered = Completer<void>();
    final data = _rnd(90000, 83);
    var done = false;
    final send = mA
        .sendFileStreaming(b, 'blocked-read.bin', data.length, (o, l) async {
          if (!entered.isCompleted) entered.complete();
          await gate.future;
          return Uint8List.sublistView(data, o, o + l);
        }, close: () async {})
        .then<void>(
          (_) {
            done = true;
          },
          onError: (Object _) {
            done = true;
          },
        );
    try {
      await entered.future.timeout(const Duration(seconds: 3));
      await mA.dispose().timeout(const Duration(seconds: 3));
      await send.timeout(const Duration(seconds: 3));
      expect(done, isTrue);
      expect(
        tA.sentPayloads.where(
          (p) => WireEnvelope.decode(p).kind == WireKind.contentManifest,
        ),
        isEmpty,
      );
      gate.complete();
      await send.timeout(const Duration(seconds: 3));
      expect(done, isTrue);
    } finally {
      if (!gate.isCompleted) gate.complete();
    }
  });
  test('retained send descriptor close cannot hold shutdown', () async {
    final data = _rnd(90000, 99);
    final gate = Completer<void>();
    final closing = Completer<void>();
    await mB.setFileDownloadPolicy(
      mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
    );
    expect(
      await mA.sendFileStreaming(
        b,
        'idle-source.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {
          if (!closing.isCompleted) closing.complete();
          await gate.future;
        },
      ),
      isNotNull,
    );
    var done = false;
    final dispose = mA.dispose().then((_) => done = true);
    try {
      await closing.future.timeout(const Duration(seconds: 3));
      await dispose.timeout(const Duration(seconds: 3));
      expect(gate.isCompleted, isFalse);
      gate.complete();
      expect(done, isTrue);
    } finally {
      if (!gate.isCompleted) gate.complete();
    }
  });
  test('hash failure is surfaced even if closing descriptor stalls', () async {
    final gate = Completer<void>();
    final closing = Completer<void>();
    Object? failure;
    final send = mA
        .sendFileStreaming(
          b,
          'read-failed.bin',
          90000,
          (o, l) async => throw StateError('fixture disk unavailable'),
          close: () async {
            if (!closing.isCompleted) closing.complete();
            await gate.future;
          },
        )
        .then<void>(
          (_) {},
          onError: (Object error) {
            failure = error;
          },
        );
    try {
      await closing.future.timeout(const Duration(seconds: 3));
      await send.timeout(const Duration(seconds: 3));
      expect(gate.isCompleted, isFalse);
      gate.complete();
      expect(failure, isA<StateError>());
    } finally {
      if (!gate.isCompleted) gate.complete();
    }
  });

  test('source inventory retries share the actual pending read', () async {
    await mB.dispose();
    await sB.close();
    final storage = _ContactReadGateStorage();
    sB = storage;
    await sB.open(password: 'b', createIfMissing: true);
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
    );
    // No available source, so the request ends after inventory rather than
    // opening a real stream. The fixture holds only the read.
    await sB.upsertContact(Contact(nodeId: a, status: ContactStatus.blocked));
    storage.holdSources = true;
    final cid = 'a' * 64;
    try {
      await runZoned(
        () async {
          for (var i = 0; i < 3; i++) {
            await mB
                .downloadContentFromAny([a], cid)
                .timeout(const Duration(seconds: 2));
            await Future<void>.delayed(const Duration(milliseconds: 85));
          }
          expect(storage.inventoryReads, 1);
          expect(storage.release.isCompleted, false);
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (_, p, z, d, c) => p.createTimer(
            z,
            d == const Duration(seconds: 15)
                ? const Duration(milliseconds: 60)
                : d == const Duration(seconds: 3)
                ? const Duration(milliseconds: 20)
                : d,
            c,
          ),
        ),
      );
    } finally {
      storage.release.complete();
      await pumpEventQueue();
    }
  });
  test('repeated downloads share slow source inventory', () async {
    await mB.dispose();
    await sB.close();
    final storage = _ContactReadGateStorage();
    sB = storage;
    await sB.open(password: 'b', createIfMissing: true);
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
    )..start();
    await sB.upsertContact(Contact(nodeId: a, status: ContactStatus.accepted));
    final data = _rnd(90000, 702);
    final cid = await advertiseFromA(data);
    storage.holdSources = true;
    final gate = Completer<void>();
    final opened = Completer<void>();
    tB.beforeStreamOpen = (_) async {
      if (!opened.isCompleted) opened.complete();
      await gate.future;
    };
    final one = mB.downloadContent(a, cid);
    one.ignore();
    Future<ContentDownloadResult>? two;
    try {
      await opened.future.timeout(const Duration(seconds: 3));
      expect(storage.inventoryReads, 1);
      two = mB.downloadContent(a, cid);
      two.ignore();
      await Future<void>.delayed(const Duration(milliseconds: 450));
      expect(storage.inventoryReads, 1);
      expect(storage.release.isCompleted, isFalse);
    } finally {
      if (!storage.release.isCompleted) storage.release.complete();
      if (!gate.isCompleted) gate.complete();
      await one.timeout(const Duration(seconds: 6));
      if (two != null) await two.timeout(const Duration(seconds: 6));
    }
  });
  test('reoffer contact lookup has a bounded deadline', () async {
    await mB.dispose();
    await sB.close();
    final storage = _ContactReadGateStorage();
    sB = storage;
    await sB.open(password: 'b', createIfMissing: true);
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
    )..start();
    await sB.upsertContact(Contact(nodeId: a, status: ContactStatus.accepted));
    storage.heldPeer = a;
    final cid = ContentManifest.fromBytes(
      'known.bin',
      _rnd(8192, 88),
    ).contentId;
    var done = false;
    final send = mB.requestContentReoffer(a, cid).then((v) {
      done = true;
      return v;
    });
    try {
      await storage.entered.future.timeout(const Duration(seconds: 3));
      expect(await send.timeout(const Duration(seconds: 4)), isFalse);
      expect(done, isTrue);
      expect(storage.release.isCompleted, isFalse);
      storage.release.complete();
    } finally {
      if (!storage.release.isCompleted) storage.release.complete();
    }
  });
  test(
    'stalled legacy manifest recovery retires without declaring file gone',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'xveil-recover-deadline',
      );
      addTearDown(() => dir.delete(recursive: true));
      final bytes = _rnd(90000, 206);
      final file = await File('${dir.path}/legacy.bin').writeAsBytes(bytes);
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      final cid = (await mA.sendFileStreaming(
        b,
        'legacy.bin',
        bytes.length,
        (offset, length) async =>
            Uint8List.sublistView(bytes, offset, offset + length),
        close: () async {},
        sourcePath: file.path,
      ))!;
      await mA.dispose();
      await sA.putSetting('served:$cid', file.path);
      await sA.storeFile(
        '$kContentManifestFilePrefix$cid',
        Uint8List.fromList([0xff]),
      );
      final gate = Completer<VeilServeSource?>();
      final entered = Completer<void>();
      final retired = Completer<void>();
      var opens = 0;
      mA = MessagingService(tA, sA, contentPacing: Duration.zero)
        ..sourceOpener = (path) async {
          if (++opens == 1) {
            entered.complete();
            return gate.future;
          }
          return veilSourceOpener(path);
        }
        ..start();
      tA.sentPayloads.clear();
      Future<void> ask() => mA.deliverInbound(
        InboundMessage(
          src: b,
          payload: contentReofferEnvelope(cid).encode(),
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      final first = ask();
      try {
        await entered.future.timeout(const Duration(seconds: 3));
        await first.timeout(const Duration(seconds: 17));
        expect(gate.isCompleted, isFalse);
        expect(
          tA.sentPayloads.any(
            (p) => WireEnvelope.decode(p).kind == WireKind.contentGone,
          ),
          isFalse,
        );
        await ask().timeout(const Duration(seconds: 4));
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(opens, greaterThanOrEqualTo(2));
        expect(
          tA.sentPayloads.any(
            (p) => WireEnvelope.decode(p).kind == WireKind.contentManifest,
          ),
          isTrue,
        );
        gate.complete((
          read: (o, l) async => Uint8List.sublistView(bytes, o, o + l),
          close: () async => retired.complete(),
        ));
        await retired.future.timeout(const Duration(seconds: 2));
      } finally {
        if (!gate.isCompleted) gate.complete(null);
      }
    },
  );

  test('persisted source inventory cannot delay an available offer', () async {
    await mB.dispose();
    await sB.close();
    final storage = _ContactReadGateStorage();
    sB = storage;
    await sB.open(password: 'b', createIfMissing: true);
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
    )..start();
    await sB.upsertContact(Contact(nodeId: a, status: ContactStatus.accepted));
    final bytes = _rnd(90000, 711);
    final cid = await advertiseFromA(bytes);
    storage.holdSources = true;
    final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
    got.ignore();
    final download = mB.downloadContent(a, cid);
    try {
      await storage.entered.future.timeout(const Duration(seconds: 2));
      expect(
        await download.timeout(const Duration(seconds: 2)),
        ContentDownloadResult.started,
      );
      await got.timeout(const Duration(seconds: 5));
      expect(storage.release.isCompleted, isFalse);
      expect(storage.release.isCompleted, isFalse);
      expect(await sB.loadFile(cid), bytes);
    } finally {
      if (!storage.release.isCompleted) storage.release.complete();
    }
  });
  test('cold multi-holder lookup bounds concurrent manifest probes', () async {
    final peers = List.generate(12, (i) => _id(20 + i));
    for (final peer in peers) {
      await sB.upsertContact(
        Contact(nodeId: peer, status: ContactStatus.accepted),
      );
    }
    final gate = Completer<void>();
    final entered = <NodeId>{};
    final all = Completer<void>();
    tB.openStreamFailures = 1000;
    tB.beforeStreamOpen = (peer) async {
      entered.add(peer);
      if (entered.length == 2 && !all.isCompleted) all.complete();
      await gate.future;
    };
    final cid = ContentManifest.fromBytes(
      'not-held.bin',
      _rnd(8192, 22),
    ).contentId;
    final pull = mB.downloadContentFromAny(peers, cid);
    pull.ignore();
    try {
      await all.future.timeout(const Duration(seconds: 3));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(entered.length, 2);
      expect(tB.openedStreamCount, 0);
    } finally {
      gate.complete();
      await pull.timeout(const Duration(seconds: 10));
    }
  });
  test('slow alternate holder lookup cannot block healthy source', () async {
    await mB.dispose();
    await sB.close();
    final storage = _ContactReadGateStorage();
    sB = storage;
    await sB.open(password: 'b', createIfMissing: true);
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
    )..start();
    await sB.upsertContact(Contact(nodeId: a, status: ContactStatus.accepted));
    final alternate = _id(7);
    await sB.upsertContact(
      Contact(nodeId: alternate, status: ContactStatus.accepted),
    );
    final bytes = _rnd(90000, 708);
    final cid = await advertiseFromA(bytes);
    storage.heldPeer = alternate;
    final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
    got.ignore();
    final download = mB.downloadContentFromAny([a, alternate], cid);
    try {
      await storage.entered.future.timeout(const Duration(seconds: 3));
      expect(
        await download.timeout(const Duration(seconds: 2)),
        ContentDownloadResult.started,
      );
      await got.timeout(const Duration(seconds: 5));
      expect(storage.release.isCompleted, isFalse);
      expect(await sB.loadFile(cid), bytes);
    } finally {
      if (!storage.release.isCompleted) storage.release.complete();
    }
  });
  test('withdrawal aborts a pending automatic compact-offer stream', () async {
    const id = 'compact-file-withdrawn';
    final data = _rnd(8192, 102);
    final m = ContentManifest.fromBytes('withdrawn.bin', data);
    final opening = Completer<void>();
    final release = Completer<void>();
    final closed = Completer<void>();
    tB.beforeStreamOpen = (_) async {
      if (!opening.isCompleted) opening.complete();
      await release.future;
    };
    tB.openStreamWrappers.add(
      (stream) => _OnCloseStream(
        stream,
        onClose: () {
          if (!closed.isCompleted) closed.complete();
        },
      ),
    );
    Future<void> deliver(WireEnvelope frame) => mB.deliverInbound(
      InboundMessage(
        src: a,
        payload: frame.encode(),
        provenance: SenderProvenance.sessionPeer,
      ),
    );
    try {
      await deliver(
        contentManifestEnvelope(
          jsonEncode({
            'ref': 1,
            'id': m.contentId,
            'name': m.name,
            'size': m.size,
            'mid': id,
            'sq': 1,
          }),
        ),
      );
      await opening.future.timeout(const Duration(seconds: 2));
      await deliver(
        const WireEnvelope.del(id).withFrameId('delete-compact-file'),
      );
      expect(await sB.isMessageDeleted(a.hex, id), isTrue);
      expect(mB.offeredContentCount, 0);
    } finally {
      release.complete();
    }
    await closed.future.timeout(const Duration(seconds: 2));
    expect(tB.openStreamAttemptCount, 1);
    expect(mB.fetchingCount, 0);
    expect(await sB.hasFile(m.contentId), isFalse);
  });

  for (final stream in [false, true]) {
    test(
      'a stored copy can serve with unreadable source metadata (stream=$stream)',
      () async {
        await mA.dispose();
        final storage = _ServeRecordReadFailure();
        sA = storage;
        await sA.open(password: 'a', createIfMissing: true);
        await sA.upsertContact(
          Contact(nodeId: b, status: ContactStatus.accepted),
        );
        await mB.setFileDownloadPolicy(
          mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
        );
        mA = MessagingService(tA, sA, contentPacing: Duration.zero)..start();
        final data = _rnd(40000, 221);
        final cid = await mA.sendContent(b, data, 'stored-copy.bin');
        expect(await sA.hasFile(cid), isTrue);
        expect(await sA.loadFile('mf:$cid'), isNotNull);
        await mA.dispose();
        storage.unreadableKey = 'served:$cid';
        mA = MessagingService(tA, sA, contentPacing: Duration.zero)..start();

        if (stream) {
          final client = (await tB.openStream(a))!;
          try {
            await client.write(
              Uint8List(48)..setAll(0, [
                for (var i = 0; i < cid.length; i += 2)
                  int.parse(cid.substring(i, i + 2), radix: 16),
              ]),
            );
            final received = BytesBuilder(copy: false);
            while (true) {
              final next = await client.read().timeout(
                const Duration(seconds: 4),
              );
              if (next.isEmpty) break;
              received.add(next);
            }
            expect(_containsSlice(received.takeBytes(), data), isTrue);
          } finally {
            await client.close();
          }
        } else {
          final chunk = tB
              .messages()
              .map((inbound) => WireEnvelope.decode(inbound.payload))
              .where((envelope) => envelope.kind == WireKind.pieceChunk)
              .map((envelope) => parsePieceChunk(envelope.body))
              .firstWhere(
                (part) => part.contentId == cid && part.chunkIndex == 0,
              )
              .timeout(const Duration(seconds: 4));
          final delivered = expectLater(chunk, completes);
          await mA.deliverInbound(
            InboundMessage(
              src: b,
              payload: pieceRequestEnvelope(
                contentId: cid,
                indices: [0],
              ).withFrameId('creq:$cid').encode(),
              provenance: SenderProvenance.sessionPeer,
            ),
          );
          await delivered;
          final payload = (await chunk).data;
          expect(payload, Uint8List.sublistView(data, 0, payload.length));
        }
      },
    );
  }

  test(
    'resending a file keeps the active stream and its restart path',
    () async {
      const name = 'resend-during-pull.bin';
      const originalPath = 'mem://original.bin';
      final bytes = _rnd(100000, 228);
      final cid = ContentManifest.fromBytes(name, bytes).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      final reading = Completer<void>();
      final release = Completer<void>();
      var serving = false;
      var originalCloses = 0;
      var temporaryCloses = 0;
      Future<Uint8List> read(int offset, int length) async =>
          Uint8List.sublistView(bytes, offset, offset + length);
      await mA.sendFileStreaming(
        b,
        name,
        bytes.length,
        (offset, length) async {
          if (serving) {
            if (!reading.isCompleted) reading.complete();
            await release.future;
          }
          return read(offset, length);
        },
        close: () async {
          originalCloses++;
        },
        sourcePath: originalPath,
      );
      serving = true;
      final stream = (await tB.openStream(a))!;
      try {
        await stream.write(
          Uint8List(48)..setAll(0, [
            for (var i = 0; i < cid.length; i += 2)
              int.parse(cid.substring(i, i + 2), radix: 16),
          ]),
        );
        await reading.future.timeout(const Duration(seconds: 4));
        expect(
          await mA.sendFileStreaming(
            b,
            name,
            bytes.length,
            read,
            close: () async {
              temporaryCloses++;
            },
            sourcePath: 'mem://another.bin',
          ),
          cid,
        );
        expect(originalCloses, 0);
        expect(temporaryCloses, 1);
        expect(
          (await sA.loadMessages(b.hex)).map((row) => row.id),
          hasLength(2),
        );
        final record = jsonDecode((await sA.getSetting('served:$cid'))!) as Map;
        expect(record['path'], originalPath);
        release.complete();
        final received = BytesBuilder(copy: false);
        while (true) {
          final next = await stream.read().timeout(const Duration(seconds: 4));
          if (next.isEmpty) break;
          received.add(next);
        }
        expect(_containsSlice(received.takeBytes(), bytes), isTrue);
      } finally {
        if (!release.isCompleted) release.complete();
        await stream.close();
      }
    },
  );

  test(
    'automatic datagrams retire a concurrent manual stream handshake',
    () async {
      const name = 'concurrent-offer.bin';
      final bytes = _rnd(280017, 290);
      final cid = await advertiseFromA(bytes, name: name);
      final opened = Completer<_ConnectionGateStream>();
      tB.openStreamWrappers.add((stream) {
        final gate = _ConnectionGateStream(stream, null);
        opened.complete(gate);
        return gate;
      });
      final errors = <String>[];
      final failed = mB.contentDownloadFailed.listen(errors.add);
      addTearDown(failed.cancel);
      final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      final gate = await opened.future.timeout(const Duration(seconds: 2));
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 1000000),
      );
      await mB.deliverInbound(
        InboundMessage(
          src: a,
          payload: contentManifestEnvelope(
            jsonEncode(ContentManifest.fromBytes(name, bytes).toJson()),
          ).encode(),
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await received.timeout(const Duration(seconds: 5));
      expect(await sB.loadFile(cid), bytes);
      for (var i = 0; i < 50 && !gate.ended; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(gate.ended, isTrue);
      expect(tB.openStreamAttemptCount, 1);
      expect(errors, isEmpty);
    },
  );

  for (final plain in [false, true]) {
    test('a stalled stream resumes over datagrams during reoffer '
        '(plain=$plain)', () async {
      await mB.dispose();
      mB = MessagingService(
        tB,
        sB,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamPayloadIdleTimeout: const Duration(seconds: 3),
      )..start();
      final bytes = _rnd(2 * ContentManifest.defaultPieceSize + 8192, 277);
      final cid = await advertiseFromA(bytes, name: 'resume-on-datagrams.bin');
      tA.dropAckFrames = true;
      tA.acceptStreamWrappers.add(
        (stream) => _BlackholeWriteStream(stream, passBytes: 350 * 1024),
      );
      final output = Uint8List(bytes.length);
      const path = 'mem://resume-on-datagrams.bin';
      final writeOffsets = <int>[];
      final received = mB.contentReceived
          .firstWhere((event) => event.contentId == cid)
          .timeout(const Duration(seconds: 10));
      received.ignore();

      final result = plain
          ? await mB.downloadContentToFile(
              a,
              cid,
              path,
              write: (offset, piece) async {
                writeOffsets.add(offset);
                output.setRange(offset, offset + piece.length, piece);
              },
              close: () async {},
            )
          : await mB.downloadContent(a, cid);
      expect(result, ContentDownloadResult.started);
      await received;

      final frames = tB.sentPayloads.map(WireEnvelope.decode).toList();
      expect(
        frames.map((frame) => frame.kind),
        contains(WireKind.contentReoffer),
      );
      final requests = frames
          .where((frame) => frame.kind == WireKind.pieceRequest)
          .map((frame) => parsePieceRequest(frame.body))
          .toList();
      expect(requests.first.indices, [2]);
      expect(requests[1].indices, [1, 2]);
      expect(
        requests
            .skip(1)
            .expand((request) => request.indices ?? request.bitmaps!.keys)
            .toSet(),
        {1, 2},
      );
      expect(tB.openStreamAttemptCount, 1);
      if (plain) {
        expect(writeOffsets, unorderedEquals([0, 262144, 524288]));
        expect(output, bytes);
        expect(await sB.getSetting('saved:$cid'), path);
      } else {
        expect(await sB.loadFile(cid), bytes);
      }
    });

    test('a stalled single-holder handshake switches to verified datagrams '
        '(plain=$plain)', () async {
      final bytes = _rnd(ContentManifest.defaultPieceSize + 8192, 274);
      final cid = await advertiseFromA(bytes, name: 'stalled-handshake.bin');
      late _ConnectionGateStream gate;
      tB.openStreamWrappers.add(
        (stream) => gate = _ConnectionGateStream(stream, null),
      );
      final output = Uint8List(bytes.length);
      const path = 'mem://stalled-handshake.bin';
      var closes = 0;
      final errors = <String>[];
      final failed = mB.contentDownloadFailed.listen(errors.add);
      addTearDown(failed.cancel);
      final received = mB.contentReceived
          .firstWhere((event) => event.contentId == cid)
          .timeout(const Duration(seconds: 9));
      received.ignore();

      final result = plain
          ? await mB.downloadContentToFile(
              a,
              cid,
              path,
              write: (offset, piece) async {
                output.setRange(offset, offset + piece.length, piece);
              },
              close: () async {
                closes++;
              },
            )
          : await mB.downloadContent(a, cid);
      expect(result, ContentDownloadResult.started);
      await received;

      expect(gate.ended, isTrue);
      expect(tB.openStreamAttemptCount, 1);
      expect(errors, isEmpty);
      final requests = tB.sentPayloads
          .map(WireEnvelope.decode)
          .where((envelope) => envelope.kind == WireKind.pieceRequest)
          .map((envelope) => parsePieceRequest(envelope.body));
      expect(requests.first.indices, [1]);
      if (plain) {
        expect(output, bytes);
        expect(closes, 1);
        expect(await sB.getSetting('saved:$cid'), path);
      } else {
        expect(await sB.loadFile(cid), bytes);
      }
    });

    test(
      'a file falls back to datagrams when every reliable stream is unavailable (plain=$plain)',
      () async {
        await mB.dispose();
        mB = MessagingService(
          tB,
          sB,
          contentPacing: Duration.zero,
          plainFileStream: true,
          streamRangeParallelism: 2,
          streamPullMaxAttempts: 1,
          streamRequestTimeout: const Duration(milliseconds: 150),
        )..start();
        const name = 'datagram-recovery.bin';
        final data = _rnd(700000, 219);
        final cid = await advertiseFromA(data, name: name);
        tB.openStreamFailures = 100;
        final output = Uint8List(data.length);
        const destination = 'mem://datagram-recovery.bin';
        var closes = 0;
        final event = mB.contentReceived
            .firstWhere((event) => event.contentId == cid)
            .timeout(const Duration(seconds: 10));
        final received = expectLater(event, completes);
        final result = plain
            ? await mB.downloadContentToFile(
                a,
                cid,
                destination,
                write: (offset, bytes) async {
                  output.setRange(offset, offset + bytes.length, bytes);
                },
                close: () async {
                  closes++;
                },
              )
            : await mB.downloadContent(a, cid);
        expect(result, ContentDownloadResult.started);
        await received;
        expect(tB.openedStreamCount, 0);
        expect(tB.openStreamAttemptCount, greaterThan(0));
        if (plain) {
          expect(output, data);
          expect(await sB.getSetting('saved:$cid'), destination);
          expect(closes, 1);
        } else {
          expect(await sB.loadFile(cid), data);
        }
      },
    );
  }

  for (final datagrams in [false, true]) {
    test(
      'download replaces a damaged stored piece (datagrams=$datagrams)',
      () async {
        await mB.dispose();
        mB = MessagingService(
          tB,
          sB,
          contentPacing: Duration.zero,
          streamRangeEnabled: false,
          streamPullMaxAttempts: 1,
          streamRequestTimeout: const Duration(milliseconds: 150),
        )..start();
        const name = 'repair.bin';
        const pieceSize = ContentManifest.defaultPieceSize;
        final data = _rnd(pieceSize + 4096, 335);
        final manifest = ContentManifest.fromBytes(name, data);
        final cid = manifest.contentId;
        final damaged = Uint8List.fromList(data.sublist(0, pieceSize));
        damaged[0] ^= 0xff;
        await sB.storeFilePiece(
          cid,
          0,
          manifest.pieceCount,
          pieceSize,
          manifest.size,
          damaged,
          name: name,
        );
        expect(await sB.hasFile(cid), isFalse);
        expect(await advertiseFromA(data, name: name), cid);
        if (datagrams) tB.openStreamFailures = 100;
        final received = mB.contentReceived.firstWhere(
          (e) => e.contentId == cid,
        );
        received.ignore();
        expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
        await received.timeout(const Duration(seconds: 10));
        expect(tB.openedStreamCount, datagrams ? 0 : 1);
        expect(await sB.loadFile(cid), data);
      },
    );
  }

  for (final (route, cancel) in [
    ('sequential', false),
    ('ranges', false),
    ('datagrams', false),
    ('datagrams', true),
  ]) {
    test(
      'a stored download retries local finalization ($route, cancel=$cancel)',
      () async {
        await mB.dispose();
        await sB.close();
        final storage = _DownloadManifestWriteStorage();
        sB = storage;
        await storage.open(password: 'b', createIfMissing: true);
        await storage.upsertContact(
          Contact(nodeId: a, status: ContactStatus.accepted),
        );
        mB =
            MessagingService(
                tB,
                sB,
                contentPacing: Duration.zero,
                streamRangeEnabled: route == 'ranges',
                streamRangeParallelism: 2,
                streamPullMaxAttempts: 1,
                streamRequestTimeout: const Duration(milliseconds: 150),
              )
              ..downloadResumeBackoffBase = Duration(
                milliseconds: cancel ? 300 : 50,
              );
        mB.start();
        final data = _rnd(ContentManifest.defaultPieceSize + 4096, 692);
        final cid = await advertiseFromA(data, name: 'finish-stored.bin');
        if (route == 'datagrams') tB.openStreamFailures = 100;
        final firstFailure = Completer<void>();
        var failures = 0;
        storage.beforeWrite = (id) async {
          if (id == 'mf:$cid' && failures < 2 && await storage.hasFile(cid)) {
            if (failures++ == 0) firstFailure.complete();
            throw const FileSystemException('Cannot save the manifest');
          }
        };
        final row = (await sB.loadMessages(
          a.hex,
        )).singleWhere((message) => message.fileContentId == cid);
        bool isReceipt(WireEnvelope e) =>
            e.kind == WireKind.ack && e.id == row.id;
        final receipt = tA
            .messages()
            .map((m) => WireEnvelope.decode(m.payload))
            .firstWhere(isReceipt);
        receipt.ignore();
        var completed = false;
        final completion = mB.contentReceived
            .firstWhere((e) => e.contentId == cid)
            .then((_) => completed = true);
        completion.ignore();
        final sentBeforeDownload = tB.sentPayloads.length;
        expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
        await firstFailure.future.timeout(const Duration(seconds: 5));
        final streamAttempts = tB.openStreamAttemptCount;
        expect(await sB.loadFile(cid), data);
        expect(await mB.pendingAutoResumeContentIds(), contains(cid));
        if (cancel) {
          await mB.cancelContentDownload(cid);
          await Future<void>.delayed(const Duration(milliseconds: 400));
          expect(failures, 1);
          expect(completed, isFalse);
          expect(
            tB.sentPayloads
                .skip(sentBeforeDownload)
                .map(WireEnvelope.decode)
                .any(isReceipt),
            isFalse,
          );
          expect(await mB.pendingAutoResumeContentIds(), isEmpty);
          expect(await sB.loadFile(cid), data);
          return;
        }
        await completion.timeout(const Duration(seconds: 3));
        await receipt.timeout(const Duration(seconds: 3));
        expect(failures, 2);
        expect(tB.openStreamAttemptCount, streamAttempts);
        expect((await sB.loadMessages(a.hex)).map((message) => message.id), [
          row.id,
        ]);
      },
    );
  }

  test('an unanswered datagram probe leaves a slow stream available', () async {
    final bytes = _rnd(ContentManifest.defaultPieceSize + 8192, 275);
    final cid = await advertiseFromA(bytes, name: 'slow-handshake.bin');
    tA.dropPieceChunks = true;
    tB.openStreamWrappers.add(
      (stream) => _ConnectionGateStream(stream, const Duration(seconds: 3)),
    );
    final received = mB.contentReceived
        .firstWhere((event) => event.contentId == cid)
        .timeout(const Duration(seconds: 9));
    received.ignore();

    expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
    await received;

    expect(tB.openStreamAttemptCount, 1);
    final requests = tB.sentPayloads
        .map(WireEnvelope.decode)
        .where((envelope) => envelope.kind == WireKind.pieceRequest);
    expect(requests, hasLength(1));
    expect(await sB.loadFile(cid), bytes);
  });

  test('late probe chunks cannot restart a cancelled download', () async {
    final bytes = _rnd(ContentManifest.defaultPieceSize + 8192, 276);
    final cid = await advertiseFromA(bytes, name: 'cancelled-probe.bin');
    final probeArrived = Completer<void>();
    final releaseChunks = Completer<void>();
    addTearDown(() {
      if (!releaseChunks.isCompleted) releaseChunks.complete();
    });
    final lastProbeChunk = tB
        .messages()
        .firstWhere((message) {
          final envelope = WireEnvelope.decode(message.payload);
          if (envelope.kind != WireKind.pieceChunk) return false;
          final chunk = parsePieceChunk(envelope.body);
          return chunk.chunkIndex == chunk.chunkCount - 1;
        })
        .timeout(const Duration(seconds: 9));
    lastProbeChunk.ignore();
    tA.beforeSend = (payload) async {
      if (WireEnvelope.decode(payload).kind != WireKind.pieceChunk) return;
      if (!probeArrived.isCompleted) probeArrived.complete();
      await releaseChunks.future;
    };
    late _ConnectionGateStream gate;
    tB.openStreamWrappers.add(
      (stream) => gate = _ConnectionGateStream(stream, null),
    );

    expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
    await probeArrived.future.timeout(const Duration(seconds: 6));
    await mB.cancelContentDownload(cid);
    releaseChunks.complete();
    await lastProbeChunk;
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(gate.ended, isTrue);
    expect(mB.fetchingCount, 0);
    expect(await sB.hasFile(cid), isFalse);
    expect(
      tB.sentPayloads
          .map(WireEnvelope.decode)
          .where((envelope) => envelope.kind == WireKind.pieceRequest),
      hasLength(1),
    );
  });

  for (final source in ['route', 'session', 'signed', 'denied']) {
    test(
      'pending reference follows a new session only with consent: $source',
      () async {
        final allowDirect = source != 'denied';
        await mA.dispose();
        await mB.dispose();
        var permitted = false;
        mA = MessagingService(
          tA,
          sA,
          contentPacing: Duration.zero,
          p2pStreamAllowed: (_) async => true,
        )..start();
        mB = MessagingService(
          tB,
          sB,
          contentPacing: Duration.zero,
          p2pStreamAllowed: (_) async => permitted,
          streamRequestTimeout: const Duration(seconds: 10),
        )..start();
        final bytes = _rnd(100000, 419);
        const name = 'pending-ref.bin';
        tA.peer = null;
        final cid = await advertiseFromA(bytes, name: name);
        tA.peer = tB;
        await mB.deliverInbound(
          InboundMessage(
            src: a,
            payload: contentManifestEnvelope(
              jsonEncode({
                'ref': 1,
                'id': cid,
                'name': name,
                'size': bytes.length,
              }),
            ).encode(),
            provenance: SenderProvenance.sessionPeer,
          ),
        );
        final opening = Completer<_ConnectionGateStream>();
        tB.openStreamWrappers.add((stream) {
          final gate = _ConnectionGateStream(
            stream,
            allowDirect ? null : const Duration(milliseconds: 600),
          );
          opening.complete(gate);
          return gate;
        });
        final received = mB.contentReceived.firstWhere(
          (e) => e.contentId == cid,
        );
        received.ignore();
        final download = mB.downloadContent(a, cid);
        final gate = await opening.future.timeout(const Duration(seconds: 3));
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(gate.pending, isNotEmpty);
        permitted = allowDirect;
        void incoming(SenderProvenance provenance) {
          tB._in.add(
            InboundMessage(
              src: a,
              payload: const WireEnvelope.ack('pending-probe').encode(),
              provenance: provenance,
            ),
          );
        }

        mB.onDirectSessionUp(b);
        incoming(SenderProvenance.signed);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(gate.ended, isFalse);
        if (source == 'signed') {
          tB.activePeers = [
            PeerInfo(
              nodeId: a,
              state: PeerState.active,
              direction: PeerDirection.inbound,
              transport: 'test',
            ),
          ];
          incoming(SenderProvenance.signed);
        } else if (source == 'session') {
          incoming(SenderProvenance.sessionPeer);
        } else {
          mB.onDirectSessionUp(a);
        }
        expect(
          await download.timeout(const Duration(seconds: 3)),
          ContentDownloadResult.started,
        );
        await received.timeout(const Duration(seconds: 3));
        expect(await sB.loadFile(cid), bytes);
        expect(tB.p2pOpenedStreamCount, allowDirect ? 2 : 0);
        expect(gate.ended, isTrue);
      },
    );
  }

  for (final scenario in ['header', 'payload', 'range', 'compact offer']) {
    test(
      'a stalled direct $scenario uses the anonymous stream to the same holder',
      () async {
        await mA.dispose();
        await mB.dispose();
        final range = scenario == 'range';
        final compact = scenario == 'compact offer';
        final partialPayload = scenario == 'payload' || range;
        final bytes = _rnd(partialPayload ? 700000 : 100000, 229);
        const name = 'same-holder-fallback.bin';
        final cid = ContentManifest.fromBytes(name, bytes).contentId;
        mA = MessagingService(
          tA,
          sA,
          contentPacing: Duration.zero,
          p2pStreamAllowed: (_) async => true,
        )..start();
        mB = MessagingService(
          tB,
          sB,
          contentPacing: Duration.zero,
          p2pStreamAllowed: (_) async => true,
          streamRangeEnabled: range,
          streamRangeParallelism: range ? 1 : null,
          streamRangeTargetBytes: 1024 * 1024,
          streamPullMaxAttempts: 1,
          streamPayloadIdleTimeout: const Duration(milliseconds: 150),
        );
        mB.streamManifestFirstByteTimeout = const Duration(milliseconds: 150);
        mB.start();
        if (compact) tA.peer = null;
        await advertiseFromA(bytes, name: name);
        if (compact) {
          tA.peer = tB;
          await mB.deliverInbound(
            InboundMessage(
              src: a,
              payload: contentManifestEnvelope(
                jsonEncode({
                  'ref': 1,
                  'id': cid,
                  'name': name,
                  'size': bytes.length,
                }),
              ).encode(),
              provenance: SenderProvenance.sessionPeer,
            ),
          );
        }
        var stuckStreams = 0;
        tA.wrapAcceptedP2P = (stream) {
          if (stuckStreams++ > 0 && compact) return stream;
          return _BlackholeWriteStream(
            stream,
            passBytes: partialPayload ? 350 * 1024 : 0,
          );
        };
        final anonymousRequest = BytesBuilder(copy: false);
        tB.openStreamWrappers.add(
          (stream) => _RecordingStream(stream, anonymousRequest),
        );

        // Make sure the direct listener can serve the synthetic fault.
        bool acceptingDirect() => tA.activeP2PAccepts == 1;
        final ready = Stopwatch()..start();
        while (!acceptingDirect() &&
            ready.elapsed < const Duration(seconds: 4)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(acceptingDirect(), isTrue);

        final received = mB.contentReceived.firstWhere(
          (e) => e.contentId == cid,
        );
        received.ignore();
        expect(
          await mB.downloadContent(a, cid).timeout(const Duration(seconds: 4)),
          ContentDownloadResult.started,
        );
        await received.timeout(const Duration(seconds: 4));
        expect(await sB.loadFile(cid), bytes);
        expect(tB.p2pOpenedStreamCount, compact ? 2 : 1);
        expect(tB.localP2PStreamCloses, compact ? 2 : 1);
        expect(tB.openStreamAttemptsByPeer, {a.hex: 1});
        final offset = ContentStreamCredit.offset(
          ByteData.sublistView(anonymousRequest.toBytes()).getUint64(32),
        );
        expect(offset, switch (scenario) {
          'payload' => ContentManifest.defaultPieceSize,
          'range' => allOf(
            greaterThan(ContentManifest.defaultPieceSize),
            lessThan(350 * 1024),
          ),
          'compact offer' => bytes.length,
          _ => 0,
        });
      },
    );
  }

  for (final range in [false, true]) {
    for (final scenario in [
      'recovered',
      'second reset',
      'substantial second reset',
      'consent revoked',
      'sender withdrew',
      'idle unchanged',
      'idle handover',
      'idle handover revoked',
      'idle handover second reset',
    ]) {
      test(
        'productive direct ${range ? 'range' : 'sequential'} reset: $scenario',
        () async {
          await mA.dispose();
          await mB.dispose();
          var allowed = true;
          var senderAllows = true;
          final substantial = scenario == 'substantial second reset';
          mA = MessagingService(
            tA,
            sA,
            contentPacing: Duration.zero,
            p2pStreamAllowed: (_) async => senderAllows,
          )..start();
          mB = MessagingService(
            tB,
            sB,
            contentPacing: Duration.zero,
            p2pStreamAllowed: (_) async => allowed,
            streamRangeEnabled: range,
            streamRangeParallelism: range ? 1 : null,
            streamRangeTargetBytes: substantial
                ? 16 * 1024 * 1024
                : 1024 * 1024,
            streamPullMaxAttempts: 1,
            streamPayloadIdleTimeout: const Duration(milliseconds: 200),
          )..start();
          final bytes = _rnd(substantial ? 12 * 1024 * 1024 : 1000000, 812);
          final cid = await advertiseFromA(bytes, name: 'productive-reset.bin');
          final resets = scenario.contains('second reset') ? 2 : 1;
          var opened = 0;
          tA.wrapAcceptedP2P = (stream) {
            if (opened++ >= resets) return stream;
            return _BlackholeWriteStream(
              stream,
              passBytes: substantial ? 5 * 1024 * 1024 : 350 * 1024,
              closeOnCut: !scenario.startsWith('idle'),
              onCut: () {
                if (scenario.contains('handover')) tB.networkChangeGeneration++;
                if (scenario.endsWith('revoked')) allowed = false;
                if (scenario == 'sender withdrew') senderAllows = false;
              },
            );
          };
          final received = mB.contentReceived.firstWhere(
            (e) => e.contentId == cid,
          );
          received.ignore();
          expect(
            await mB
                .downloadContent(a, cid)
                .timeout(const Duration(seconds: 4)),
            ContentDownloadResult.started,
          );
          await received.timeout(const Duration(seconds: 15));
          expect(await sB.loadFile(cid), bytes);
          expect(
            tB.p2pOpenedStreamCount,
            scenario.endsWith('revoked') || scenario == 'idle unchanged'
                ? 1
                : (substantial ? 3 : 2),
          );
          expect(
            tB.openStreamAttemptCount,
            scenario == 'recovered' || scenario == 'idle handover' || substantial
                ? 0
                : 1,
          );
        },
      );
    }
  }

  test('datagram retries advance past holders that send no pieces', () async {
    await mB.dispose();
    mB =
        MessagingService(
            tB,
            sB,
            contentPacing: Duration.zero,
            streamPayloadIdleTimeout: const Duration(milliseconds: 180),
            streamPullMaxAttempts: 1,
          )
          ..downloadResumeLiveGrace = Duration.zero
          ..downloadResumeBackoffBase = const Duration(milliseconds: 20)
          ..downloadResumeBackoffCap = const Duration(milliseconds: 20)
          ..start();
    final data = _rnd(48000, 805);
    const name = 'datagram-holders.bin';
    final cid = await advertiseFromA(data, name: name);
    tA.dropPieceChunks = true;
    final oldOffer = tA.sentPayloads.firstWhere(
      (payload) =>
          WireEnvelope.decode(payload).kind == WireKind.contentManifest,
    );
    var deliveredLateOffer = false;

    final sources = [a];
    for (final index in [3, 4]) {
      final holder = _id(index);
      final transport = _StreamLink(holder)..dropPieceChunks = index == 3;
      final storage = HiddenVolumeStorage(_mem());
      await storage.open(password: 'fixture', createIfMissing: true);
      final service = MessagingService(
        transport,
        storage,
        contentPacing: Duration.zero,
      )..start();
      addTearDown(() async {
        await service.dispose();
        await transport.dispose();
        await storage.close();
      });
      transport.routes[b.hex] = tB;
      tB.routes[holder.hex] = transport;
      if (!transport.dropPieceChunks) {
        transport.beforeSend = (payload) async {
          if (deliveredLateOffer ||
              WireEnvelope.decode(payload).kind != WireKind.pieceChunk) {
            return;
          }
          deliveredLateOffer = true;
          await mB.deliverInbound(
            InboundMessage(
              src: a,
              payload: oldOffer,
              provenance: SenderProvenance.sessionPeer,
            ),
          );
          await pumpEventQueue();
        };
      }
      await storage.upsertContact(
        Contact(nodeId: b, status: ContactStatus.accepted),
      );
      await sB.upsertContact(
        Contact(nodeId: holder, status: ContactStatus.accepted),
      );
      expect(await service.sendContent(b, data, name), cid);
      final deadline = Stopwatch()..start();
      Future<bool> hasOffer() async => (await sB.loadMessages(
        holder.hex,
      )).any((message) => message.fileContentId == cid);
      while (!await hasOffer() &&
          deadline.elapsed < const Duration(seconds: 2)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(await hasOffer(), isTrue);
      sources.add(holder);
    }

    tB.openStreamFailures = 100;
    // Alternate offers are already known. Do not let a new reoffer pick the
    // datagram sender indirectly while testing idle failover.
    tB.holdReoffers = true;
    final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
    received.ignore();
    expect(
      await mB.downloadContentFromAny(sources, cid),
      ContentDownloadResult.noOffer,
    );
    await received.timeout(const Duration(seconds: 4));
    expect(await sB.loadFile(cid), data);
    expect(deliveredLateOffer, isTrue);
    expect([
      for (var i = 0; i < tB.sentPayloads.length; i++)
        if (WireEnvelope.decode(tB.sentPayloads[i]).kind ==
            WireKind.pieceRequest)
          tB.sentTo[i],
    ], sources.map((node) => node.hex).toList());
  });

  for (final corruptPieces in [1, 3]) {
    final retry = corruptPieces > 1;
    test(
      retry
          ? 'a datagram fetch retries after consecutive hash mismatches'
          : 'a datagram fetch survives an isolated hash mismatch',
      () async {
        await mB.dispose();
        mB =
            MessagingService(
                tB,
                sB,
                streamPayloadIdleTimeout: const Duration(seconds: 10),
                streamPullMaxAttempts: 1,
              )
              ..downloadResumeLiveGrace = Duration.zero
              ..downloadResumeBackoffBase = const Duration(milliseconds: 20)
              ..downloadResumeBackoffCap = const Duration(milliseconds: 20)
              ..start();
        final bytes = _rnd(96, 698);
        final damaged = Uint8List.fromList(bytes)..[0] ^= 0xff;
        final cid = await advertiseFromA(bytes, name: 'corrupt-datagram.bin');
        tA.dropPieceChunks = true;
        tB.openStreamFailures = 100;
        tB.holdReoffers = true;
        final started = Completer<void>();
        tB.beforeSend = (payload) async {
          if (WireEnvelope.decode(payload).kind == WireKind.pieceRequest &&
              !started.isCompleted) {
            started.complete();
          }
        };
        final received = mB.contentReceived.firstWhere(
          (e) => e.contentId == cid,
        );
        received.ignore();
        final failure = retry
            ? mB.contentDownloadFailed.where((id) => id == cid).skip(1).first
            : null;
        failure?.ignore();
        expect(
          await mB.downloadContentFromAny([a], cid),
          ContentDownloadResult.noOffer,
        );
        await started.future.timeout(const Duration(seconds: 2));
        mB
          ..downloadResumeBackoffBase = const Duration(minutes: 1)
          ..downloadResumeBackoffCap = const Duration(minutes: 1);

        Future<void> deliver(NodeId peer, Uint8List data) => mB.deliverInbound(
          InboundMessage(
            src: peer,
            provenance: SenderProvenance.sessionPeer,
            payload: pieceChunkEnvelope(
              contentId: cid,
              pieceIndex: 0,
              chunkIndex: 0,
              chunkCount: 1,
              data: data,
            ).encode(),
          ),
        );
        if (!retry) {
          // A late packet from another accepted contact cannot spend this
          // holder's retries or replace the data in its piece buffer.
          final other = _id(3);
          await sB.upsertContact(
            Contact(nodeId: other, status: ContactStatus.accepted),
          );
          for (var i = 0; i < 3; i++) {
            await deliver(other, damaged);
          }
        }
        for (var i = 0; i < corruptPieces; i++) {
          await deliver(a, damaged);
        }
        expect(await sB.fileSize(cid), isNull);
        if (failure != null) {
          // The corruption limit should retire the request before its idle timer.
          await failure.timeout(const Duration(seconds: 2));
          expect(await mB.pendingAutoResumeContentIds(), contains(cid));
          tA.dropPieceChunks = false;
          await mB.reconcileOnConnect();
        } else {
          await deliver(a, bytes);
        }
        await received.timeout(const Duration(seconds: 5));
        expect(await sB.loadFile(cid), bytes);
      },
    );
  }

  for (final firstSource in ['opening', 'connecting', 'healthy']) {
    test(
      'a sequential download selects a ready holder (first=$firstSource)',
      () async {
        await mB.dispose();
        mB = MessagingService(
          tB,
          sB,
          contentPacing: Duration.zero,
          streamRangeHedgeAfter: const Duration(milliseconds: 30),
          streamRequestTimeout: const Duration(seconds: 10),
        )..start();
        final c = _id(3);
        final tC = _StreamLink(c)..peer = tB;
        tB.routes[c.hex] = tC;
        final sC = HiddenVolumeStorage(_mem());
        await sC.open(password: 'c', createIfMissing: true);
        final mC = MessagingService(tC, sC, contentPacing: Duration.zero)
          ..start();
        final releaseOpen = Completer<void>();
        addTearDown(() async {
          if (!releaseOpen.isCompleted) releaseOpen.complete();
          await mC.dispose();
          await sC.close();
        });
        await sC.upsertContact(
          Contact(nodeId: b, status: ContactStatus.accepted),
        );
        await sB.upsertContact(
          Contact(nodeId: c, status: ContactStatus.accepted),
        );
        final bytes = _rnd(100000, 432);
        const name = 'two-holders.bin';
        final cid = await advertiseFromA(bytes, name: name);
        await mC.sendFileStreaming(
          b,
          name,
          bytes.length,
          (offset, length) async =>
              Uint8List.sublistView(bytes, offset, offset + length),
          close: () async {},
        );
        await Future<void>.delayed(const Duration(milliseconds: 80));
        if (firstSource == 'opening') {
          tB.beforeStreamOpen = (peer) async {
            if (peer == a) await releaseOpen.future;
          };
        } else if (firstSource == 'connecting') {
          tB.openStreamWrappers.add(
            (stream) => _ConnectionGateStream(stream, null),
          );
        }

        final received = mB.contentReceived.firstWhere(
          (e) => e.contentId == cid,
        );
        received.ignore();
        expect(
          await mB.downloadContent(a, cid).timeout(const Duration(seconds: 3)),
          ContentDownloadResult.started,
        );
        await received.timeout(const Duration(seconds: 3));
        expect(await sB.loadFile(cid), bytes);
        final usesBackup = firstSource != 'healthy';
        expect(tB.openStreamAttemptsByPeer, {
          a.hex: 1,
          if (usesBackup) c.hex: 1,
        });
        releaseOpen.complete();
        final expectedCloses = usesBackup ? 2 : 1;
        final closing = Stopwatch()..start();
        while (tB.localStreamCloses != expectedCloses &&
            closing.elapsed < const Duration(seconds: 2)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(tB.localStreamCloses, expectedCloses);
      },
    );
  }

  for (final headerBytes in [0, 5]) {
    test('a compact offer can resolve from a holder that sends the full '
        'manifest (stalled holder sends $headerBytes bytes)', () async {
      await mB.dispose();
      mB = MessagingService(
        tB,
        sB,
        contentPacing: Duration.zero,
        streamRangeHedgeAfter: const Duration(milliseconds: 30),
      )..start();
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      final c = _id(3);
      final tC = _StreamLink(c);
      tB.routes[c.hex] = tC;
      tA.peer = null; // Deliver only the compact wire offers below.
      final sC = HiddenVolumeStorage(_mem());
      await sC.open(password: 'c', createIfMissing: true);
      final mC = MessagingService(tC, sC, contentPacing: Duration.zero)
        ..start();
      addTearDown(() async {
        await mC.dispose();
        await sC.close();
      });
      await sB.upsertContact(
        Contact(nodeId: c, status: ContactStatus.accepted),
      );
      await sC.upsertContact(
        Contact(nodeId: b, status: ContactStatus.accepted),
      );
      final bytes = _rnd(100000, 453);
      const name = 'two-compact-offers.bin';
      final cid = ContentManifest.fromBytes(name, bytes).contentId;
      for (final (peer, sender) in [(a, mA), (c, mC)]) {
        await sender.sendFileStreaming(
          b,
          name,
          bytes.length,
          (offset, length) async =>
              Uint8List.sublistView(bytes, offset, offset + length),
          close: () async {},
        );
        await mB.deliverInbound(
          InboundMessage(
            src: peer,
            payload: contentManifestEnvelope(
              jsonEncode({
                'ref': 1,
                'id': cid,
                'name': name,
                'size': bytes.length,
              }),
            ).encode(),
            provenance: SenderProvenance.sessionPeer,
          ),
        );
      }
      tA.acceptStreamWrappers.add(
        (stream) => _BlackholeWriteStream(stream, passBytes: headerBytes),
      );
      var stalledProbeClosed = false;
      tB.openStreamWrappers.add(
        (stream) =>
            _OnCloseStream(stream, onClose: () => stalledProbeClosed = true),
      );
      final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      received.ignore();
      expect(
        await mB.downloadContent(a, cid).timeout(const Duration(seconds: 3)),
        ContentDownloadResult.started,
      );
      await received.timeout(const Duration(seconds: 3));
      expect(await sB.loadFile(cid), bytes);
      expect(tB.openStreamAttemptsByPeer, {a.hex: 1, c.hex: 2});
      expect(stalledProbeClosed, isTrue);
    });
  }

  Future<Uint8List> readFromA(String cid) async {
    final stream = (await tB.openStream(a))!;
    try {
      await stream.write(
        Uint8List(48)..setAll(0, [
          for (var i = 0; i < cid.length; i += 2)
            int.parse(cid.substring(i, i + 2), radix: 16),
        ]),
      );
      final all = BytesBuilder(copy: false);
      while (true) {
        final next = await stream.read().timeout(
          const Duration(seconds: 20),
        );
        if (next.isEmpty) break;
        all.add(next);
      }
      return all.takeBytes();
    } finally {
      await stream.close();
    }
  }

  Future<String> storeLegacyReplica(Uint8List bytes) async {
    // Older profiles kept the file and manifest without a scope setting.
    final manifest = ContentManifest.fromBytes('movie.bin', bytes);
    final cid = manifest.contentId;
    await sA.storeFile(cid, bytes, name: manifest.name);
    await sA.storeFile(
      'mf:$cid',
      Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
      name: 'manifest',
    );
    return cid;
  }

  test('revocation during cold reoffer suppresses the manifest', () async {
    await mA.dispose();
    await sA.close();
    final storage = _ManifestReadGateStorage();
    sA = storage;
    await sA.open(password: 'a', createIfMissing: true);
    await sA.upsertContact(Contact(nodeId: b, status: ContactStatus.accepted));
    final bytes = _rnd(16000, 418);
    final cid = await storeLegacyReplica(bytes);
    tA.peer = null;
    mA = MessagingService(tA, sA, contentPacing: Duration.zero)..start();
    final announced = Completer<void>();
    tA.beforeSend = (payload) async {
      if (WireEnvelope.decode(payload).kind == WireKind.groupContentManifest &&
          !announced.isCompleted) {
        announced.complete();
      }
    };
    mA.grantGroupContentServe(b, cid, groupId: a);
    await announced.future.timeout(const Duration(seconds: 3));
    tA.sentPayloads.clear();
    storage.heldId = 'mf:$cid';
    final request = mA.deliverInbound(
      InboundMessage(
        src: b,
        payload: contentReofferEnvelope(cid).encode(),
        provenance: SenderProvenance.sessionPeer,
      ),
    );
    try {
      await storage.entered.future.timeout(const Duration(seconds: 3));
      mA.retainGroupContentGrants(a, (_) => false);
    } finally {
      storage.release.complete();
    }
    await request;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(
      tA.sentPayloads.map((p) => WireEnvelope.decode(p).kind),
      isNot(contains(WireKind.contentManifest)),
    );
  });

  test(
    'an unmarked replica cannot inherit another contact’s bare offer',
    () async {
      final other = _id(3);
      await sA.upsertContact(
        Contact(nodeId: other, status: ContactStatus.accepted),
      );
      tA.peer = null;
      final bytes = _rnd(16000, 417);
      final cid = await mA.sendContent(other, bytes, 'scope.bin');
      await mA.dispose();
      mA = MessagingService(tA, sA, contentPacing: Duration.zero)..start();
      tA.peer = tB;
      expect(await readFromA(cid), isEmpty);
      await mA.sendContent(b, bytes, 'scope.bin');
      expect(_containsSlice(await readFromA(cid), bytes), isTrue);
    },
  );

  test(
    'legacy replica requires a grant after restart even for contacts',
    () async {
      final bytes = _rnd(16000, 413);
      final cid = await storeLegacyReplica(bytes);
      await mA.dispose();
      mA = MessagingService(tA, sA, contentPacing: Duration.zero)..start();
      expect(await sA.getSetting('group-content:$cid'), isNull);
      expect(await readFromA(cid), isEmpty);
      tA.peer = null;
      Future<void> request(Uint8List payload) => mA.deliverInbound(
        InboundMessage(
          src: b,
          payload: payload,
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      Future<void> ask() async {
        await request(contentReofferEnvelope(cid).encode());
        await request(
          pieceRequestEnvelope(contentId: cid, indices: [0]).encode(),
        );
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }

      List<WireKind> sent() => tA.sentPayloads
          .map((p) => WireEnvelope.decode(p).kind)
          .where(
            (k) => k == WireKind.pieceChunk || k == WireKind.contentManifest,
          )
          .toList();

      await ask();
      expect(sent(), isEmpty);
      mA.grantGroupContentServe(b, cid, groupId: a);
      await ask();
      expect(sent(), contains(WireKind.pieceChunk));
      mA.retainGroupContentGrants(a, (_) => false);
      final before = sent();
      await ask();
      expect(sent(), before);
      tA.peer = tB;
      expect(await readFromA(cid), isEmpty);
      expect(await advertiseFromA(bytes), cid);
      expect(_containsSlice(await readFromA(cid), bytes), isTrue);
    },
  );

  test('removal from one group preserves a second lease for the same file', () async {
    final bytes = _rnd(16000, 412);
    final cid = await mA.registerGroupContent(bytes, name: 'shared.bin');
    mA.grantGroupContentServe(b, cid, groupId: a);
    mA.grantGroupContentServe(b, cid, groupId: b);
    mA.retainGroupContentGrants(a, (_) => false);
    expect(_containsSlice(await readFromA(cid), bytes), isTrue);
    mA.retainGroupContentGrants(b, (_) => false);
    expect(await readFromA(cid), isEmpty);
  });

  test('a private offer independently permits the same group file', () async {
    final bytes = _rnd(16000, 411);
    final cid = await mA.registerGroupContent(bytes, name: 'movie.bin');
    expect(await readFromA(cid), isEmpty);
    mA.grantGroupContentServe(b, cid);
    expect(_containsSlice(await readFromA(cid), bytes), isTrue);
    await mA.dispose();
    mA = MessagingService(tA, sA, contentPacing: Duration.zero)..start();
    expect(await readFromA(cid), isEmpty);
    expect(await advertiseFromA(bytes), cid);
    expect(_containsSlice(await readFromA(cid), bytes), isTrue);
  });

  for (final mode in [
    'revoked',
    'record-lost',
    'stored-copy',
    'moved',
    'changed',
    'mid-read',
  ]) {
    test('live source stream preserves its policy: $mode', () async {
      final dir = await Directory.systemTemp.createTemp('xveil-live-source');
      addTearDown(() => dir.delete(recursive: true));
      var bytes = _rnd(16000, 402);
      final original = Uint8List.fromList(bytes);
      final file = File('${dir.path}/delegated.bin');
      await file.writeAsBytes(bytes);
      await file.setLastModified(DateTime.utc(2020, 1, 1));
      var granted = true;
      var liveReads = 0;
      final delegated = mode != 'moved' && mode != 'changed';
      mA.sourceOpener = veilSourceOpener;
      mA.servedSourceAuthorizer = (_, _) async => granted;
      final cid = await mA.registerGroupContentStreaming(
        'delegated.bin',
        bytes.length,
        (offset, length) async {
          liveReads++;
          return Uint8List.sublistView(bytes, offset, offset + length);
        },
        close: () async {},
        sourcePath: file.path,
        sourceRoots: delegated ? [dir.path] : const [],
      );
      if (mode == 'record-lost') await sA.putSetting('served:$cid', '');
      mA.grantGroupContentServe(b, cid);
      Future<Uint8List> pull() => readFromA(cid);

      expect(
        _containsSlice(await pull(), original),
        isTrue,
        reason: 'the active source must serve the original bytes',
      );
      final readsBefore = liveReads;
      if (mode == 'stored-copy') await sA.storeFile(cid, original);
      if (mode == 'moved') await file.delete();
      if (mode == 'changed') {
        bytes = _rnd(original.length, 403);
        await file.writeAsBytes(bytes);
        await file.setLastModified(DateTime.utc(2021, 1, 1));
      }
      granted = mode == 'mid-read';
      if (mode == 'mid-read') {
        mA.sourceOpener = (path) async {
          final source = await veilSourceOpener(path);
          if (source == null) return null;
          return (
            read: (offset, length) async {
              final data = await source.read(offset, length);
              granted = false;
              return data;
            },
            close: source.close,
          );
        };
      }
      final result = await pull();
      if (mode == 'stored-copy') {
        expect(_containsSlice(result, original), isTrue);
        expect(
          liveReads,
          readsBefore,
          reason: 'a stored copy must not read the now-ungranted original',
        );
      } else if (mode == 'moved') {
        expect(
          _containsSlice(result, original),
          isTrue,
          reason: 'a valid live source survives a missing picker path',
        );
      } else {
        expect(
          _containsSlice(result, bytes),
          isFalse,
          reason:
              'failed durable verification cannot authorize raw RAM fallback',
        );
      }
    });
  }

  for (final mode in ['cold', 'never', 'silent', 'cancel']) {
    test(
      'stream readiness separates connection from manifest timeout: $mode',
      () async {
        await mB.dispose();
        mB = MessagingService(
          tB,
          sB,
          contentPacing: Duration.zero,
          plainFileStream: true,
          streamPullMaxAttempts: 1,
          streamOpenWriteGrace: Duration.zero,
          streamRequestTimeout: Duration(
            milliseconds: mode == 'never' ? 160 : 1000,
          ),
        )..streamManifestFirstByteTimeout = const Duration(milliseconds: 60);
        mB.start();
        final data = _rnd(60000, 1041);
        final cid = await advertiseFromA(data, name: 'readiness.bin');
        late _ConnectionGateStream gate;
        tB.openStreamWrappers.add(
          (stream) => gate = _ConnectionGateStream(
            stream,
            (mode == 'never' || mode == 'cancel')
                ? null
                : Duration(milliseconds: mode == 'cold' ? 300 : 0),
          ),
        );
        if (mode == 'silent') {
          tA.acceptStreamWrappers.add(
            (stream) => _BlackholeWriteStream(stream, passBytes: 0),
          );
        }
        final outcome = Completer<bool>();
        final received = mB.contentReceived
            .where((e) => e.contentId == cid)
            .listen((_) {
              if (!outcome.isCompleted) outcome.complete(true);
            });
        final failed = mB.contentDownloadFailed.where((c) => c == cid).listen((
          _,
        ) {
          if (!outcome.isCompleted) outcome.complete(false);
        });
        addTearDown(received.cancel);
        addTearDown(failed.cancel);
        final dir = await Directory.systemTemp.createTemp('xveil-ready');
        addTearDown(() => dir.delete(recursive: true));
        final path = '${dir.path}/received.bin';
        final raf = await File(path).open(mode: FileMode.write);
        final elapsed = Stopwatch()..start();
        expect(
          await mB.downloadContentToFile(
            a,
            cid,
            path,
            write: (offset, bytes) async {
              await raf.setPosition(offset);
              await raf.writeFrom(bytes);
            },
            close: raf.close,
          ),
          ContentDownloadResult.started,
        );
        if (mode == 'cancel') {
          await mB.cancelContentDownload(cid);
          expect(gate.ended, isTrue);
          expect(mB.fetchingCount, 0);
          return;
        }
        expect(
          await outcome.future.timeout(const Duration(seconds: 4)),
          mode == 'cold',
        );
        expect(tB.openStreamAttemptCount, 1);
        if (mode == 'cold') {
          expect(await File(path).readAsBytes(), data);
        } else {
          expect(gate.ended, isTrue);
          expect(elapsed.elapsedMilliseconds, lessThan(900));
          if (mode == 'never') {
            expect(elapsed.elapsedMilliseconds, greaterThanOrEqualTo(120));
          }
        }
      },
    );
  }

  for (final ranged in [false, true]) {
    test(
      'credit negotiation falls back to a legacy sender ranged=$ranged',
      () async {
        var wall = DateTime.now();
        var elapsed = wall;
        await mB.dispose();
        mB = MessagingService(
          tB,
          sB,
          contentPacing: Duration.zero,
          plainFileStream: true,
          streamRangeParallelism: ranged ? 1 : null,
          now: () => wall,
          retryNow: () => elapsed,
        )..start();
        var markedRequests = 0;
        for (var i = 0; i < 32; i++) {
          tA.acceptStreamWrappers.add(
            (stream) => _LegacyOffsetParser(stream, () => markedRequests++),
          );
        }
        for (var pass = 0; pass < 3; pass++) {
          if (pass == 1) wall = wall.add(const Duration(days: 3650));
          if (pass == 2) {
            wall = wall.subtract(const Duration(days: 7300));
            elapsed = elapsed.add(const Duration(minutes: 5));
          }
          final data = _rnd(900000 + pass, 722 + pass);
          final cid = await advertiseFromA(data, name: 'legacy-$pass.bin');
          final received = mB.contentReceived.firstWhere(
            (e) => e.contentId == cid,
          );
          expect(
            await mB.downloadContent(a, cid),
            ContentDownloadResult.started,
          );
          await received.timeout(const Duration(seconds: 8));
          expect(await sB.loadFile(cid), data);
          expect(
            markedRequests,
            pass == 2 ? 2 : 1,
            reason: 'a known old peer cache expires only on elapsed time',
          );
        }
      },
    );
  }

  test(
    'legacy unmarked client receives unchanged manifest and bulk bytes',
    () async {
      final data = _rnd(900000, 910);
      final cid = await advertiseFromA(data);
      final stream = await tB.openStream(a);
      expect(stream, isNotNull);
      final request = Uint8List(48);
      for (var i = 0; i < 32; i++) {
        request[i] = int.parse(cid.substring(i * 2, i * 2 + 2), radix: 16);
      }
      await stream!.write(request);
      Future<Uint8List> readExactly(int count) async {
        final result = BytesBuilder(copy: false);
        while (result.length < count) {
          final bytes = await stream.read(maxBytes: count - result.length);
          expect(bytes, isNotEmpty);
          result.add(bytes);
        }
        return result.takeBytes();
      }

      final prefix = await readExactly(4).timeout(const Duration(seconds: 3));
      final length = prefix.buffer.asByteData().getUint32(0);
      expect(length & ContentStreamCredit.manifestFlag, 0);
      final manifest = ContentManifest.fromJson(
        jsonDecode(utf8.decode(await readExactly(length)))
            as Map<String, dynamic>,
      );
      expect(manifest!.contentId, cid);
      expect(await readExactly(data.length), data);
      await stream.close();
    },
  );

  test('unknown attachment policy never opens a direct stream', () async {
    await mB.dispose();
    bool? decision;
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
      p2pStreamAllowed: (_) async => decision,
    )..start();
    expect(await mB.inspectDirectPullPolicy(a), isNull);
    decision = false;
    expect(await mB.inspectDirectPullPolicy(a), isFalse);
    decision = true;
    expect(await mB.inspectDirectPullPolicy(a), isTrue);
    expect(tB.p2pOpenedStreamCount, 0);
    expect(tB.openedStreamCount, 0);
    decision = null;
    final bytes = _rnd(100000, 761);
    final cid = await advertiseFromA(bytes);
    final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
    got.ignore();
    expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
    await got.timeout(const Duration(seconds: 4));
    expect(await sB.loadFile(cid), bytes);
    expect(tB.p2pOpenedStreamCount, 0);
    expect(tB.openedStreamCount, greaterThan(0));
  });

  for (final stalled in [false, true]) {
    test('direct file policy fails closed on open, stalled=$stalled', () async {
      await mA.dispose();
      final pending = Completer<bool>();
      mA = MessagingService(
        tA,
        sA,
        p2pStreamAllowed: (_) async {
          if (stalled) return pending.future;
          throw StateError('unavailable');
        },
      )..start();
      final stream = (await tB.openP2PStream(a))!;
      try {
        expect(
          await stream.read(maxBytes: 4).timeout(const Duration(seconds: 4)),
          isEmpty,
        );
      } finally {
        pending.complete(true);
        await stream.close();
      }
    });
  }

  for (final change in ['read', 'credit', 'policy error', 'grant']) {
    test('direct file consent changes during $change', () async {
      await mA.dispose();
      var allowed = true;
      final credit = change == 'credit' || change == 'grant';
      mA = MessagingService(
        tA,
        sA,
        contentPacing: Duration.zero,
        plainFileStream: true,
        p2pStreamAllowed: (peer) async {
          if (!allowed && change == 'policy error') throw StateError('offline');
          return allowed && peer == b;
        },
      )..start();
      final data = _rnd(600000, 811);
      var serving = false;
      final cid = await mA.registerGroupContentStreaming(
        'permit.bin',
        data.length,
        (offset, length) async {
          if (serving && !credit) allowed = false;
          return Uint8List.sublistView(data, offset, offset + length);
        },
        close: () async {},
      );
      mA.grantGroupContentServe(b, cid, groupId: a);
      final raw = (await tB.openP2PStream(a))!;
      final request = Uint8List(48)
        ..setAll(0, [
          for (var i = 0; i < cid.length; i += 2)
            int.parse(cid.substring(i, i + 2), radix: 16),
        ]);
      if (credit) {
        request.buffer.asByteData().setUint64(
          32,
          ContentStreamCredit.offsetFlag,
        );
      }
      serving = true;
      try {
        await raw.write(request);
        Future<Uint8List> read(int count) =>
            raw.read(maxBytes: count).timeout(const Duration(seconds: 3));
        final header = (await read(4)).buffer.asByteData().getUint32(0);
        final length = header & ~ContentStreamCredit.manifestFlag;
        expect(length, greaterThan(0));
        var remaining = credit ? ContentStreamCredit.windowBytes - 4 : length;
        while (remaining > 0) {
          final part = await read(remaining);
          expect(part, isNotEmpty);
          remaining -= part.length;
        }
        if (credit) {
          if (change == 'grant') {
            mA.retainGroupContentGrants(a, (_) => false);
          } else {
            allowed = false;
          }
          await raw.write(
            Uint8List(8)
              ..buffer.asByteData().setUint64(0, ContentStreamCredit.ackBytes),
          );
        }
        expect((await read(1)).length, 0);
        expect(allowed, change == 'grant');
      } finally {
        await raw.close();
      }
      // A revoked file grant closes both routes. A direct opt-out does not.
      final anonymous = await readFromA(cid);
      if (change == 'grant') {
        expect(anonymous, isEmpty);
      } else {
        expect(_containsSlice(anonymous, data), isTrue);
      }
    });
  }

  test('credit-negotiated serve waits for the final acknowledgement', () async {
    // The entire response fits within the initial credit window. The raw
    // transport must not close merely because the last write was admitted.
    // In particular, a native relay stream can lose its unread tail on close.
    final data = _rnd(32 * 1024 + 19, 912);
    final cid = await advertiseFromA(data);
    final closed = Completer<void>();
    tA.acceptStreamWrappers.add(
      (stream) => _OnCloseStream(stream, onClose: () => closed.complete()),
    );
    final raw = (await tB.openStream(a))!;
    final request = Uint8List(48);
    for (var i = 0; i < 32; i++) {
      request[i] = int.parse(cid.substring(i * 2, i * 2 + 2), radix: 16);
    }
    request.buffer.asByteData().setUint64(32, ContentStreamCredit.offsetFlag);
    await raw.write(request);
    Future<Uint8List> readExactly(ReliableStream stream, int count) async {
      final result = BytesBuilder(copy: false);
      while (result.length < count) {
        final bytes = await stream.read(maxBytes: count - result.length);
        expect(bytes, isNotEmpty);
        result.add(bytes);
      }
      return result.takeBytes();
    }

    final prefix = await readExactly(
      raw,
      4,
    ).timeout(const Duration(seconds: 3));
    final header = prefix.buffer.asByteData().getUint32(0);
    expect(header & ContentStreamCredit.manifestFlag, isNonZero);
    final receiver = ContentStreamCreditReceiver(
      raw,
      ackTimeout: const Duration(seconds: 2),
    );
    try {
      await readExactly(receiver, header & ~ContentStreamCredit.manifestFlag);
      expect(await readExactly(receiver, data.length), data);
      await pumpEventQueue();
      expect(closed.isCompleted, isFalse, reason: 'final credit still owed');
    } finally {
      await receiver.close();
    }
    await closed.future.timeout(const Duration(seconds: 2));
  });

  for (final openingStalled in [true, false]) {
    test('a late compact offer probe cannot consume a replacement save '
        '(native open stalled=$openingStalled)', () async {
      final data = _rnd(100000, 980);
      const name = 'replacement-compact-save.bin';
      tA.peer = null;
      tB.holdReoffers = true;
      final cid = await advertiseFromA(data, name: name);
      const oldPath = '/virtual/old-compact-save.bin';
      const newPath = '/virtual/new-compact-save.bin';
      var oldCloses = 0;
      var newWrites = 0;
      final saved = Uint8List(data.length);
      tB.openStreamFailures = 10;
      expect(
        await mB.downloadContentToFile(
          a,
          cid,
          oldPath,
          write: (_, _) async => fail('old destination received bytes'),
          close: () async => oldCloses++,
        ),
        ContentDownloadResult.requestedReoffer,
      );

      final stalled = Completer<void>();
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      if (openingStalled) {
        tB.beforeStreamOpen = (_) async {
          if (stalled.isCompleted) return;
          stalled.complete();
          await release.future;
        };
      } else {
        tA.acceptStreamWrappers.add(
          (stream) => _GateWriteStream(
            stream,
            chunkBytes: 4,
            onBlocked: (probe) {
              stalled.complete();
              unawaited(release.future.then((_) => probe.release()));
            },
          ),
        );
      }
      Future<void> deliverRef() => mB.deliverInbound(
        InboundMessage(
          src: a,
          payload: contentManifestEnvelope(
            jsonEncode({
              'ref': 1,
              'id': cid,
              'name': name,
              'size': data.length,
            }),
          ).encode(),
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      tB.openStreamFailures = 0;
      await deliverRef();
      await stalled.future.timeout(const Duration(seconds: 2));
      tB.openStreamFailures = 10;
      final received = mB.contentReceived.firstWhere(
        (event) => event.contentId == cid && event.savedToPath == newPath,
      );
      received.ignore();
      expect(
        await mB.downloadContentToFile(
          a,
          cid,
          newPath,
          write: (offset, bytes) async {
            newWrites++;
            saved.setRange(offset, offset + bytes.length, bytes);
          },
          close: () async {},
        ),
        ContentDownloadResult.requestedReoffer,
      );
      final attempts = tB.openStreamAttemptCount;
      tB.openStreamFailures = 0;
      if (openingStalled) release.complete();
      final closing = Stopwatch()..start();
      while (tB.localStreamCloses == 0 &&
          closing.elapsed < const Duration(seconds: 2)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(tB.localStreamCloses, 1);
      expect(tB.openStreamAttemptCount, attempts);
      expect(oldCloses, 1);
      expect(newWrites, 0);

      if (!release.isCompleted) release.complete();
      await deliverRef();
      await received.timeout(const Duration(seconds: 3));
      expect(saved, data);
    });
  }

  test('slow file sink never overflows a bounded receive queue', () async {
    tB.receiveQueueLimit = ContentStreamCredit.windowBytes;
    final data = _rnd(4 * 1024 * 1024 + 19, 911);
    final cid = await advertiseFromA(data);
    final actual = Uint8List(data.length);
    const path = '/virtual/slow-credit.bin';
    final received = mB.contentReceived.firstWhere(
      (e) => e.contentId == cid && e.savedToPath == path,
    );
    expect(
      await mB.downloadContentToFile(
        a,
        cid,
        path,
        write: (offset, bytes) async {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          actual.setRange(offset, offset + bytes.length, bytes);
        },
        close: () async {},
      ),
      ContentDownloadResult.started,
    );
    await received.timeout(const Duration(seconds: 8));
    expect(actual, data);
    expect(
      tB.receiveQueuePeak,
      lessThanOrEqualTo(ContentStreamCredit.windowBytes),
    );
    expect(
      tB.openedStreamCount,
      1,
      reason: 'backpressure must avoid stream resets and retry opens',
    );
  });

  for (final fromAny in [false, true]) {
    test(
      'plain save joins active auto-download (${fromAny ? 'any holder' : 'one holder'})',
      () async {
        final data = _rnd(64 * 1024, 2445);
        final manifest = ContentManifest.fromBytes('active-auto.bin', data);
        final blocked = Completer<void>();
        final release = Completer<void>();
        tA.beforeSend = (payload) async {
          if (WireEnvelope.decode(payload).kind != WireKind.pieceChunk) return;
          if (!blocked.isCompleted) blocked.complete();
          await release.future;
        };
        await mA.sendFileStreaming(
          b,
          manifest.name,
          data.length,
          (offset, length) async =>
              Uint8List.sublistView(data, offset, offset + length),
          close: () async {},
        );
        await blocked.future.timeout(const Duration(seconds: 3));
        expect(mB.fetchingCount, 1);
        expect(await sB.hasFile(manifest.contentId), isFalse);

        final bytes = Uint8List(data.length);
        var closes = 0;
        const path = '/virtual/active-auto.bin';
        final saved = Completer<void>();
        final sub = mB.contentReceived.listen((event) {
          if (event.contentId == manifest.contentId &&
              event.savedToPath == path &&
              !saved.isCompleted) {
            saved.complete();
          }
        });
        addTearDown(sub.cancel);
        Future<void> write(int offset, Uint8List chunk) async =>
            bytes.setRange(offset, offset + chunk.length, chunk);
        Future<void> close() async => closes++;
        try {
          final result =
              await (fromAny
                      ? mB.downloadContentToFileFromAny(
                          [a],
                          manifest.contentId,
                          path,
                          write: write,
                          close: close,
                        )
                      : mB.downloadContentToFile(
                          a,
                          manifest.contentId,
                          path,
                          write: write,
                          close: close,
                        ))
                  .timeout(const Duration(seconds: 3));
          expect(result, ContentDownloadResult.started);
          expect(
            tB.openStreamAttemptCount + tB.p2pOpenStreamAttemptCount,
            0,
            reason:
                'saving an active download must not start a second network transfer',
          );
        } finally {
          release.complete();
        }
        await saved.future.timeout(const Duration(seconds: 3));
        expect(bytes, data);
        expect(closes, 1);
        expect(await sB.hasFile(manifest.contentId), isTrue);
        expect(mB.fetchingCount, 0);
      },
    );
  }

  for (final holdWrite in [false, true]) {
    test(
      'a replaced stream save cannot publish its old destination ($holdWrite)',
      () async {
        final data = _rnd(holdWrite ? 300000 : 32768, 2381);
        final cid = await advertiseFromA(
          data,
          name: 'replaced-stream-save.bin',
        );
        const oldPath = '/virtual/stream-old.bin';
        const newPath = '/virtual/stream-new.bin';
        final entered = Completer<void>();
        final release = Completer<void>();
        final paths = <String?>[];
        final failures = <String>[];
        final received = mB.contentReceived
            .where((event) => event.contentId == cid)
            .listen((event) => paths.add(event.savedToPath));
        final failed = mB.contentDownloadFailed.listen(failures.add);
        addTearDown(received.cancel);
        addTearDown(failed.cancel);
        int acknowledgements() => tB.sentPayloads
            .where(
              (payload) => WireEnvelope.decode(payload).kind == WireKind.ack,
            )
            .length;
        final initialAcks = acknowledgements();
        var oldCloses = 0;
        var oldWrites = 0;
        var newCloses = 0;

        try {
          expect(
            await mB.downloadContentToFile(
              a,
              cid,
              oldPath,
              write: (_, _) async {
                oldWrites++;
                if (holdWrite && oldWrites == 1) {
                  entered.complete();
                  await release.future;
                }
              },
              close: () async {
                oldCloses++;
                if (!holdWrite) {
                  entered.complete();
                  await release.future;
                }
              },
            ),
            ContentDownloadResult.started,
          );
          await entered.future.timeout(const Duration(seconds: 5));
          final saved = mB.contentReceived.firstWhere(
            (event) => event.contentId == cid && event.savedToPath == newPath,
          );
          final output = Uint8List(data.length);
          expect(
            await mB.downloadContentToFile(
              a,
              cid,
              newPath,
              write: (offset, bytes) async =>
                  output.setRange(offset, offset + bytes.length, bytes),
              close: () async => newCloses++,
            ),
            ContentDownloadResult.started,
          );
          await saved.timeout(const Duration(seconds: 5));
          expect(output, data);
        } finally {
          release.complete();
        }
        await pumpEventQueue();
        expect(tB.localStreamCloses, 2);
        expect(paths, [newPath]);
        expect(failures, isEmpty);
        expect(acknowledgements() - initialAcks, 1);
        expect(await mB.contentSavedPath(cid), newPath);
        expect(
          jsonDecode((await sB.getSetting('served:$cid'))!)['path'],
          newPath,
        );
        expect(oldWrites, 1);
        expect(oldCloses, 1);
        expect(newCloses, 1);
      },
    );
  }

  test('plain save uses a blob completed while its stream failed', () async {
    final data = _rnd(32768, 2372);
    final manifest = ContentManifest.fromBytes('arriving-cache.bin', data);
    final cid = await advertiseFromA(data, name: manifest.name);
    expect(await sB.hasFile(cid), isFalse);
    tA.acceptStreamWrappers.add(
      (stream) => _CloseOnWriteStream(
        stream,
        beforeClose: () async {
          await sB.storeFile(cid, data, name: manifest.name);
          await sB.storeFile(
            'mf:$cid',
            Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
          );
        },
      ),
    );
    // The remote route stays unusable after the concurrent receive completes.
    for (var i = 0; i < 30; i++) {
      tA.acceptStreamWrappers.add(_CloseOnWriteStream.new);
    }
    final bytes = Uint8List(data.length);
    var closes = 0;
    final failures = <String>[];
    final sub = mB.contentDownloadFailed.listen(failures.add);
    addTearDown(sub.cancel);
    final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
    expect(
      await mB.downloadContentToFile(
        a,
        cid,
        '/virtual/arriving-cache.bin',
        write: (offset, chunk) async =>
            bytes.setRange(offset, offset + chunk.length, chunk),
        close: () async => closes++,
      ),
      ContentDownloadResult.started,
    );
    final event = await received.timeout(const Duration(seconds: 3));
    expect(event.savedToPath, '/virtual/arriving-cache.bin');
    expect(bytes, data);
    expect(closes, 1);
    expect(failures, isEmpty);
    expect(
      tB.openStreamAttemptCount,
      1,
      reason: 'the completed local copy needs no further network opens',
    );
    expect(tB.localStreamCloses, 1);
  });

  test('STREAM serve: a durable source swapped after the send streams nothing, '
      'while an untouched one still streams', () async {
    // Audit X-02. `_serveStream` reopens `served:$cid`'s PATH on every pull
    // and takes the manifest from `mf:$cid` — two different moments, never
    // compared. No race is needed: replace the file after the send and every
    // later pull reads the replacement off disk and writes it to the peer.
    final workdir = await Directory.systemTemp.createTemp('xveil-stream-src');
    addTearDown(() => workdir.delete(recursive: true));
    await mB.setFileDownloadPolicy(
      mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
    );
    mA.sourceOpener = veilSourceOpener;

    Future<String> offer(String name, Uint8List bytes) async {
      await File('${workdir.path}/$name').writeAsBytes(bytes);
      await mA.sendFileStreaming(
        b,
        name,
        bytes.length,
        (o, l) async => Uint8List.sublistView(bytes, o, o + l),
        close: () async {},
        sourcePath: '${workdir.path}/$name',
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      return ContentManifest.fromBytes(name, bytes).contentId;
    }

    final honestBytes = _rnd(300000, 61);
    final honestCid = await offer('honest.bin', honestBytes);
    final swappedCid = await offer('swapped.bin', _rnd(300000, 62));

    // SAME LENGTH, different bytes — the manifest stays internally
    // consistent about size, so only hashing the bytes notices.
    final secret = _rnd(300000, 63);
    await File('${workdir.path}/swapped.bin').writeAsBytes(secret);

    // Restart the sender: serve state gone, storage kept. The durable record
    // is now the only thing pointing at the file.
    await mA.dispose();
    final mA2 =
        MessagingService(
            tA,
            sA,
            contentPacing: Duration.zero,
            plainFileStream: true,
          )
          ..sourceOpener = veilSourceOpener
          ..start();
    addTearDown(mA2.dispose);

    final servedBytes = BytesBuilder(copy: false);
    for (var i = 0; i < 16; i++) {
      tA.acceptStreamWrappers.add((s) => _RecordingStream(s, servedBytes));
    }

    // THE CONTROL, first: an untouched durable offer still streams. A fix
    // that refused everything would "close" this and break the feature.
    await mB.downloadContent(a, honestCid);
    for (var i = 0; i < 200; i++) {
      if (await sB.loadFile(honestCid) != null) break;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(
      await sB.loadFile(honestCid),
      honestBytes,
      reason: 'an untouched durable offer must still stream after a restart',
    );
    expect(
      servedBytes.length,
      greaterThan(0),
      reason: 'the control has to show bytes actually leaving the sender',
    );

    // THE FINDING: the swapped one must put nothing on the wire.
    servedBytes.clear();
    await mB.downloadContent(a, swappedCid);
    await Future<void>.delayed(const Duration(seconds: 3));

    final onTheWire = servedBytes.toBytes();
    expect(
      _containsSlice(onTheWire, secret),
      isFalse,
      reason:
          'bytes of the replacement file were streamed to the peer under the '
          'content id of the file it replaced',
    );
    expect(
      onTheWire,
      isEmpty,
      reason:
          'the sender wrote ${onTheWire.length} bytes for a content id whose '
          'file had been replaced — it must refuse the offer, not serve it',
    );
    expect(await sB.loadFile(swappedCid), isNull);
  }, timeout: const Timeout(Duration(seconds: 120)));

  test('a swarm pull never opens a stream to ourselves', () async {
    // A node listed among the sources for content it does not hold used to be
    // probed like any other: the parallel manifest race skipped the
    // eligibility check that the serial loop after it applies. The probe can
    // only fail — if we held the bytes we would not be fetching them — so it
    // cost a native stream open and abort on every retry, forever, and its
    // failure sat in the log beside the real ones.
    //
    // The download itself is expected to hang: nobody has the content and the
    // pull waits on real timeouts. What matters is WHO was contacted, so this
    // watches the attempts rather than the outcome.
    final cid = List.filled(
      32,
      0xAB,
    ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
    tA.openStreamAttemptsByPeer.clear();

    unawaited(mA.downloadContentFromAny([a, b], cid));
    await Future<void>.delayed(const Duration(seconds: 2));

    expect(
      tA.openStreamAttemptsByPeer[b.hex] ?? 0,
      greaterThan(0),
      reason: 'the real candidate was asked — so the pull path did run',
    );
    expect(
      tA.openStreamAttemptsByPeer[a.hex] ?? 0,
      0,
      reason: 'and we were never asked to serve ourselves',
    );
  });

  test(
    'STREAM download: receiver pulls a multi-piece file over a reliable '
    'stream, verifies every piece, stores it (no datagram chunk/re-request)',
    () async {
      final data = _rnd(500000, 7); // ~2 pieces
      final cid = ContentManifest.fromBytes('movie.bin', data).contentId;
      // A advertises + serves-from-source; B is "always ask" so it stays an OFFER.
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      await mA.sendFileStreaming(
        b,
        'movie.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final got = mB.contentReceived.first;
      final r = await mB.downloadContent(a, cid);
      expect(r, ContentDownloadResult.started);
      final ev = await got.timeout(const Duration(seconds: 20));
      expect(ev.contentId, cid);
      expect(
        await sB.loadFile(cid),
        data,
        reason: 'pulled + verified the whole',
      );
    },
  );

  for (final directDownload in [true, false]) {
    final route = directDownload ? 'direct' : 'anonymous';
    test(
      'the $route download completes while the other accept waits',
      () async {
        await mA.dispose();
        await mB.dispose();
        // Start on a fresh transport so there is no accept from setUp already
        // parked in the anonymous receiver.
        tA = _StreamLink(a)..peer = tB;
        tB.peer = tA;
        final acceptEntered = Completer<void>();
        final releaseAccept = Completer<void>();
        Future<void> holdAccept() async {
          if (!acceptEntered.isCompleted) acceptEntered.complete();
          await releaseAccept.future;
        }

        if (directDownload) {
          tA.beforeAnonymousAccept = holdAccept;
        } else {
          tA.beforeP2PAccept = holdAccept;
        }
        addTearDown(() => releaseAccept.complete());
        mA = MessagingService(
          tA,
          sA,
          contentPacing: Duration.zero,
          p2pStreamAllowed: (_) async => true,
        )..start();
        mB = MessagingService(
          tB,
          sB,
          contentPacing: Duration.zero,
          p2pStreamAllowed: (_) async => directDownload,
        )..start();
        await acceptEntered.future.timeout(const Duration(seconds: 2));
        final bytes = _rnd(100000, 761);
        final cid = await advertiseFromA(
          bytes,
          name: 'independent-accepts.bin',
        );
        final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
        got.ignore();
        expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
        await got.timeout(const Duration(seconds: 2));
        expect(await sB.loadFile(cid), bytes);
        expect(tB.p2pOpenedStreamCount, directDownload ? 1 : 0);
        expect(tB.openedStreamCount, directDownload ? 0 : 1);
        expect(tA.maxConcurrentAnonymousAccepts, 1);
        expect(tA.maxConcurrentP2PAccepts, 1);
      },
    );
  }

  test(
    'a parked direct accept follows the replacement service policy',
    () async {
      await mA.dispose();
      final waiting = Completer<void>();
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      tA.beforeP2PAccept = () async {
        if (!waiting.isCompleted) waiting.complete();
        await release.future;
      };
      mA = MessagingService(tA, sA, p2pStreamAllowed: (_) async => true)
        ..start();
      await waiting.future.timeout(const Duration(seconds: 3));

      await mA.dispose();
      mA = MessagingService(tA, sA)..start();
      final direct = (await tB.openP2PStream(a))!;
      addTearDown(direct.abort);
      release.complete();

      final received = await direct
          .read(maxBytes: 1)
          .timeout(const Duration(seconds: 2));
      expect(received, isEmpty);
      expect(tA.activeP2PAccepts, 0);
      expect(tA.maxConcurrentP2PAccepts, 1);
      expect(tA.maxConcurrentAnonymousAccepts, 1);
    },
  );

  test(
    'messaging restart hands the parked accept loop to the replacement without '
    'a second concurrent accept or restart delay',
    () async {
      expect(tB.activeAnonymousAccepts, 1);
      expect(tB.maxConcurrentAnonymousAccepts, 1);

      final sw = Stopwatch()..start();
      await mB.dispose();
      mB = MessagingService(
        tB,
        sB,
        contentPacing: Duration.zero,
        plainFileStream: true,
      )..start();
      sw.stop();

      expect(sw.elapsed, lessThan(const Duration(milliseconds: 500)));
      expect(
        tB.maxConcurrentAnonymousAccepts,
        1,
        reason: 'the replacement must reuse the transport accept broker',
      );

      final data = _rnd(350000, 702);
      await mA.setFileDownloadPolicy(
        mA.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      final cid = await mB.sendFileStreaming(
        a,
        'after-restart.bin',
        data.length,
        (offset, length) async =>
            Uint8List.sublistView(data, offset, offset + length),
        close: () async {},
      );
      expect(cid, isNotNull);
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final got = mA.contentReceived.firstWhere(
        (event) => event.contentId == cid,
      );
      expect(await mA.downloadContent(b, cid!), ContentDownloadResult.started);
      await got.timeout(const Duration(seconds: 10));
      expect(await sA.loadFile(cid), data);
      expect(tB.maxConcurrentAnonymousAccepts, 1);
    },
  );

  test('dispose aborts and joins an active stream serve', () async {
    final data = _rnd(600000, 703);
    final cid = await advertiseFromA(data, name: 'dispose-serve.bin');
    final blocked = Completer<_GateWriteStream>();
    tA.acceptStreamWrappers.add(
      (stream) => _GateWriteStream(
        stream,
        chunkBytes: 4096,
        onBlocked: (gate) {
          if (!blocked.isCompleted) blocked.complete(gate);
        },
      ),
    );

    expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
    final gate = await blocked.future.timeout(const Duration(seconds: 5));
    await mA.dispose().timeout(const Duration(seconds: 2));
    expect(gate.aborted, isTrue);

    // Keep the shared tearDown idempotent by replacing the explicitly disposed
    // service; no stream work is started on this final instance.
    mA = MessagingService(
      tA,
      sA,
      contentPacing: Duration.zero,
      plainFileStream: true,
    )..start();
  });

  test('dispose does not wait for a parked native open and aborts its late '
      'stream result', () async {
    final data = _rnd(350000, 704);
    final cid = await advertiseFromA(data, name: 'pending-open.bin');
    final closesBefore = tB.localStreamCloses;
    tB.openStreamDelays[a.hex] = const Duration(milliseconds: 300);

    final pending = mB.downloadContent(a, cid);
    while (tB.openStreamAttemptCount == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }

    final sw = Stopwatch()..start();
    await mB.dispose().timeout(const Duration(milliseconds: 500));
    sw.stop();
    expect(sw.elapsed, lessThan(const Duration(milliseconds: 500)));
    expect(
      await pending.timeout(const Duration(seconds: 1)),
      ContentDownloadResult.noOffer,
      reason: 'disposal retires the pending preparation, not a new transfer',
    );

    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(
      tB.localStreamCloses,
      greaterThan(closesBefore),
      reason: 'a stream returned after disposal must be aborted, not leaked',
    );

    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
    )..start();
    expect(
      await mB.pendingAutoResumeContentIds(),
      contains(cid),
      reason: 'shutdown preserves the durable request for the next service',
    );
  });

  test(
    'user cancel aborts the live stream, clears durable resume, and permits a '
    'fresh retry',
    () async {
      final data = _rnd(600000, 701);
      final cid = await advertiseFromA(data, name: 'cancel.bin');
      final blocked = Completer<_GateWriteStream>();
      tA.acceptStreamWrappers.add(
        (stream) => _GateWriteStream(
          stream,
          chunkBytes: 4096,
          onBlocked: (gate) {
            if (!blocked.isCompleted) blocked.complete(gate);
          },
        ),
      );

      final cancelled = mB.contentDownloadCancelled.firstWhere(
        (value) => value == cid,
      );
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      final gate = await blocked.future.timeout(const Duration(seconds: 5));

      expect(await mB.pendingAutoResumeContentIds(), contains(cid));
      expect(await mB.cancelContentDownload(cid), isNull);
      expect(await cancelled.timeout(const Duration(seconds: 2)), cid);
      expect(await mB.pendingAutoResumeContentIds(), isNot(contains(cid)));
      expect(await sB.hasFile(cid), isFalse);

      gate.release();
      final got = mB.contentReceived.firstWhere(
        (event) => event.contentId == cid,
      );
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      await got.timeout(const Duration(seconds: 20));
      expect(await sB.loadFile(cid), data);
    },
  );

  test('unrelated chat history does not gate a known file source', () async {
    await mB.dispose();
    await sB.close();
    final storage = _HistoryGateStorage();
    sB = storage;
    await storage.open(password: 'b', createIfMissing: true);
    mB = MessagingService(
      tB,
      storage,
      contentPacing: Duration.zero,
      plainFileStream: true,
    )..start();
    await storage.upsertContact(
      Contact(nodeId: a, status: ContactStatus.accepted),
    );
    final unrelated = NodeId(Uint8List.fromList(List.filled(32, 0x45)));
    await storage.upsertContact(
      Contact(nodeId: unrelated, status: ContactStatus.accepted),
    );
    final data = _rnd(90000, 705);
    final cid = await advertiseFromA(data, name: 'known-holder.bin');
    expect(
      (await storage.loadConversations()).any((c) => c.id == unrelated.hex),
      isTrue,
    );
    storage.heldConversation = unrelated.hex;
    final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
    received.ignore();
    final download = mB.downloadContent(a, cid);
    try {
      expect(
        await download.timeout(const Duration(seconds: 3)),
        ContentDownloadResult.started,
      );
      await received.timeout(const Duration(seconds: 5));
      expect(await storage.loadFile(cid), data);
      expect(storage.entered.isCompleted, isFalse);
      expect(storage.scanned, isNot(contains(unrelated.hex)));
    } finally {
      if (!storage.release.isCompleted) storage.release.complete();
    }
  });

  test('stalled manifest close does not block payload', () async {
    final data = Uint8List(ContentManifest.defaultPieceSize * 96 + 123);
    final cid = await advertiseFromA(data, name: 'audit-manifest-close.bin');
    final stream = Completer<_HeldCloseStream>();
    tB.openStreamWrappers.add((inner) {
      final held = _HeldCloseStream(inner);
      stream.complete(held);
      return held;
    });
    final completion = mB.contentReceived.firstWhere((e) => e.contentId == cid);
    completion.ignore();
    final download = mB.downloadContent(a, cid);
    final held = await stream.future.timeout(const Duration(seconds: 5));
    try {
      await held.closing.future.timeout(const Duration(seconds: 5));
      expect(
        await download.timeout(const Duration(seconds: 5)),
        ContentDownloadResult.started,
      );
      await completion.timeout(const Duration(seconds: 10));
      expect(await sB.hasFile(cid), isTrue);
      expect(tB.openedStreamCount, greaterThan(1));
      expect(held.aborts, greaterThan(0));
      expect(held.release.isCompleted, isFalse);
    } finally {
      if (!held.release.isCompleted) held.release.complete();
    }
  });

  test('stalled range close does not prevent verified completion', () async {
    await mB.dispose();
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
      streamRangeParallelism: 1,
      streamRangeTargetBytes: 1024 * 1024,
    )..start();
    final data = _rnd(700000, 704);
    final cid = await advertiseFromA(data, name: 'range-close.bin');
    final stream = Completer<_HeldCloseStream>();
    tB.openStreamWrappers.add((inner) {
      final held = _HeldCloseStream(inner);
      stream.complete(held);
      return held;
    });
    var received = false;
    final completion = mB.contentReceived
        .firstWhere((e) => e.contentId == cid)
        .then((e) {
          received = true;
          return e;
        });
    completion.ignore();
    expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
    final held = await stream.future.timeout(const Duration(seconds: 5));
    try {
      await held.closing.future.timeout(const Duration(seconds: 5));
      await completion.timeout(const Duration(seconds: 5));
      expect(received, isTrue);
      expect(await sB.loadFile(cid), data);
      expect(held.aborts, greaterThan(0));
      expect(held.release.isCompleted, isFalse);
    } finally {
      if (!held.release.isCompleted) held.release.complete();
    }
  });

  test('dispose interrupts graceful close of a serving stream', () async {
    final cid = await advertiseFromA(_rnd(90000, 703), name: 'close-serve.bin');
    final stream = Completer<_HeldCloseStream>();
    tA.acceptStreamWrappers.add((inner) {
      final held = _HeldCloseStream(inner);
      stream.complete(held);
      return held;
    });
    expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
    final held = await stream.future.timeout(const Duration(seconds: 5));
    try {
      await held.closing.future.timeout(const Duration(seconds: 5));
      await mA.dispose().timeout(const Duration(milliseconds: 500));
      expect(held.aborts, 1);
    } finally {
      held.release.complete();
      await mA.dispose().timeout(const Duration(seconds: 2));
    }
  });

  test('blocked transport abort has a bounded messaging teardown', () async {
    final cid = await advertiseFromA(_rnd(90000, 703), name: 'abort.bin');
    final stream = Completer<_HeldAbortStream>();
    tB.openStreamWrappers.add((inner) {
      final held = _HeldAbortStream(inner);
      stream.complete(held);
      return held;
    });
    expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
    final held = await stream.future.timeout(const Duration(seconds: 5));
    try {
      await held.closing.future.timeout(const Duration(seconds: 5));
      var released = false;
      final disposal = mB.dispose().then((_) => released = true);
      await held.abortEntered.future.timeout(const Duration(seconds: 2));
      await disposal.timeout(const Duration(seconds: 4));
      expect(released, isTrue);
      expect(held.releaseAbort.isCompleted, isFalse);
      held.releaseAbort.complete();
      expect(held.release.isCompleted, isFalse);
    } finally {
      if (!held.releaseAbort.isCompleted) held.releaseAbort.complete();
      held.release.complete();
    }
  });

  test('dispose aborts a pull while its graceful close is pending', () async {
    final cid = await advertiseFromA(_rnd(90000, 703), name: 'close.bin');
    final stream = Completer<_HeldCloseStream>();
    tB.openStreamWrappers.add((inner) {
      final held = _HeldCloseStream(inner);
      stream.complete(held);
      return held;
    });
    expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
    final held = await stream.future.timeout(const Duration(seconds: 5));
    try {
      await held.closing.future.timeout(const Duration(seconds: 5));
      await mB.dispose().timeout(const Duration(milliseconds: 500));
      expect(held.aborts, 1);
    } finally {
      held.release.complete();
    }
  });

  test(
    'always-online session serves a proven contact device over P2P',
    () async {
      await mA.dispose();
      await mB.dispose();
      final session = MultiIdentitySession(
        SyncWrappedAsyncMultiSpaceBacking(FakeMultiSpaceBacking()),
        runtimeDirBase: '/run',
        listenPortBase: 9000,
        boot: (spec, storage) async =>
            IdentityNode(transport: tA, dispose: () async {}),
      );
      addTearDown(session.disposeAll);
      await session.bootAll([
        RosterEntry(
          label: 'sender',
          spaceKeys: Uint8List(64)..fillRange(0, 64, 1),
        ),
      ]);
      mA = session.messagingFor('sender')!;
      sA = session.storageFor('sender')! as HiddenVolumeStorage;
      await sA.upsertContact(
        Contact(nodeId: b, status: ContactStatus.accepted),
      );
      await sA.putSetting(
        kP2PGlobalPolicySettingKey,
        P2PGlobalPolicy.contacts.name,
      );
      mB = MessagingService(
        tB,
        sB,
        contentPacing: Duration.zero,
        plainFileStream: true,
        p2pStreamAllowed: (_) async => true,
      )..start();
      final device = _id(0x2D);
      tB.srcDevice = device;
      tB.p2pStreamSrc = device;
      await mB.sendText(a, 'authenticated device evidence');
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(mA.identityOfDevice(device), b);
      final bytes = _rnd(90000, 2282);
      final cid = await advertiseFromA(bytes, name: 'device-p2p.bin');
      final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      await got.timeout(const Duration(seconds: 4));
      expect(await sB.loadFile(cid), bytes);
      expect(tB.p2pOpenedStreamCount, greaterThan(0));
      expect(tB.openStreamAttemptCount, 0);
      Future<void> expectStreamDenied() async {
        final stream = (await tB.openP2PStream(a))!;
        expect(
          await stream.read(maxBytes: 4).timeout(const Duration(seconds: 3)),
          isEmpty,
        );
        await stream.close();
      }

      // A device without authenticated ownership evidence remains unknown.
      tB.p2pStreamSrc = _id(0x2E);
      await expectStreamDenied();
      tB.p2pStreamSrc = device;
      await sA.upsertContact(Contact(nodeId: b, status: ContactStatus.blocked));
      await expectStreamDenied();
      await sA.upsertContact(
        Contact(nodeId: b, status: ContactStatus.accepted),
      );
      // An explicit row for the device takes precedence over its owner's row.
      await sA.upsertContact(
        Contact(nodeId: device, status: ContactStatus.blocked),
      );
      await expectStreamDenied();
    },
  );

  test(
    'retry relearns an accepted requester device after source restart',
    () async {
      await mB.dispose();
      mB = MessagingService(
        tB,
        sB,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamPullMaxAttempts: 2,
      )..start();
      final device = _id(0x6D);
      tB.srcDevice = device;
      tB.anonStreamSrc = device;
      await mB.sendText(a, 'pre-restart authenticated device evidence');
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(mA.identityOfDevice(device), b);

      final data = _rnd(600000, 2804);
      final cid = await advertiseFromA(data, name: 'restart-requester.bin');
      final manifest = ContentManifest.fromBytes('restart-requester.bin', data);
      await sA.storeFile(cid, data, name: manifest.name);
      await sA.storeFile(
        'mf:$cid',
        Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
      );
      await mA.dispose();
      mA = MessagingService(
        tA,
        sA,
        contentPacing: Duration.zero,
        plainFileStream: true,
      )..start();
      expect(mA.identityOfDevice(device), isNull);

      final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      await got.timeout(const Duration(seconds: 5));
      expect(mA.identityOfDevice(device), b);
      expect(await sB.loadFile(cid), data);
      expect(tB.openStreamAttemptCount, 2);
      expect(tB.p2pOpenStreamAttemptCount, 0);
      expect(
        tB.sentPayloads.any(
          (bytes) => WireEnvelope.decode(bytes).kind == WireKind.contentReoffer,
        ),
        isTrue,
      );
    },
  );

  for (final loss in ['request', 'receipt', 'both']) {
    test(
      'retry recovers a lost authenticated reoffer $loss promptly',
      () async {
        await mB.dispose();
        mB = MessagingService(
          tB,
          sB,
          contentPacing: Duration.zero,
          plainFileStream: true,
          streamPullMaxAttempts: 2,
          streamRequestTimeout: const Duration(seconds: 10),
        )..start();
        final requesterDevice = _id(0x73);
        tB.srcDevice = requesterDevice;
        tB.anonStreamSrc = requesterDevice;
        final data = _rnd(300000, 2810);
        final cid = await advertiseFromA(data, name: 'lost-reoffer.bin');
        final manifest = ContentManifest.fromBytes('lost-reoffer.bin', data);
        await sA.storeFile(cid, data, name: manifest.name);
        await sA.storeFile(
          'mf:$cid',
          Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
        );
        await mA.dispose();
        mA = MessagingService(
          tA,
          sA,
          contentPacing: Duration.zero,
          plainFileStream: true,
        )..start();
        expect(mA.identityOfDevice(requesterDevice), isNull);
        var requests = 0, receipts = 0;
        tB.beforeSend = (payload) async {
          if (WireEnvelope.decode(payload).kind == WireKind.contentReoffer) {
            requests++;
            tB.holdReoffers = loss != 'receipt' && requests == 1;
          }
        };
        tA.beforeSend = (payload) async {
          final envelope = WireEnvelope.decode(payload);
          if (envelope.kind == WireKind.ack &&
              envelope.id?.startsWith('reoffer:') == true) {
            receipts++;
            tA.dropAckFrames = loss != 'request' && receipts == 1;
          }
        };
        final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
        expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
        await got.timeout(const Duration(seconds: 7));
        expect(await sB.loadFile(cid), data);
        expect(mA.identityOfDevice(requesterDevice), b);
        expect(requests, greaterThan(1));
        final frameIds = tB.sentPayloads
            .map(WireEnvelope.decode)
            .where((e) => e.kind == WireKind.contentReoffer)
            .map((e) => e.frameId)
            .toSet();
        expect(
          frameIds.length,
          1,
          reason: 'retransmits must reuse the id so the source only re-ACKs',
        );
        expect(tB.openStreamAttemptCount, 2);
      },
    );
  }

  for (final stop in ['cancel', 'block']) {
    test('reoffer retransmits stop after $stop during receipt wait', () async {
      await mB.dispose();
      mB = MessagingService(
        tB,
        sB,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamPullMaxAttempts: 2,
        streamRequestTimeout: const Duration(seconds: 10),
      )..start();
      final requesterDevice = _id(0x74);
      tB.srcDevice = requesterDevice;
      tB.anonStreamSrc = requesterDevice;
      final data = _rnd(90000, 2811);
      final cid = await advertiseFromA(data, name: 'cancel-reoffer.bin');
      await sA.storeFile(cid, data);
      await mA.dispose();
      mA = MessagingService(
        tA,
        sA,
        contentPacing: Duration.zero,
        plainFileStream: true,
      )..start();
      tB.holdReoffers = true;
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      await Future.doWhile(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        return tB.heldReoffers.length < 2;
      }).timeout(const Duration(seconds: 4));
      if (stop == 'cancel') {
        await mB.cancelContentDownload(cid);
      } else {
        await sB.upsertContact(
          Contact(nodeId: a, status: ContactStatus.blocked),
        );
      }
      final sent = tB.heldReoffers.length;
      await Future<void>.delayed(const Duration(milliseconds: 2300));
      expect(
        tB.heldReoffers.length,
        sent,
        reason: 'cancellation and withdrawn contact consent stop new sends',
      );
      expect(await sB.loadFile(cid), isNull);
    });
  }

  test(
    'a claimed reoffer cannot receive a proof receipt or consume its id',
    () async {
      final data = _rnd(90000, 2806);
      final cid = await advertiseFromA(data, name: 'claimed-reoffer.bin');
      final envelope = contentReofferEnvelope(
        cid,
      ).withFrameId('reoffer:proof-gate');
      final device = _id(0x72);
      tA.sentPayloads.clear();
      tA._in.add(
        InboundMessage(
          src: b,
          srcDevice: device,
          payload: envelope.encode(),
          provenance: SenderProvenance.claimed,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      bool acknowledged() => tA.sentPayloads.any((bytes) {
        final e = WireEnvelope.decode(bytes);
        return e.kind == WireKind.ack && e.id == envelope.frameId;
      });
      expect(acknowledged(), isFalse);
      expect(mA.identityOfDevice(device), isNull);
      tA._in.add(
        InboundMessage(
          src: b,
          srcDevice: device,
          payload: envelope.encode(),
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(acknowledged(), isTrue);
      expect(mA.identityOfDevice(device), b);
    },
  );

  for (final mode in [
    'resume',
    'cancel',
    'dispose',
    'lost-ack',
    'cancel-enqueue',
    'cancel-ratchet',
  ]) {
    test(
      'retry waits for its source to receive the authenticated reoffer ($mode)',
      () async {
        await mB.dispose();
        mB = MessagingService(
          tB,
          sB,
          contentPacing: Duration.zero,
          plainFileStream: true,
          streamPullMaxAttempts: 2,
          streamRequestTimeout: Duration(seconds: mode == 'lost-ack' ? 1 : 3),
        )..start();
        final requesterDevice = _id(0x6d), sourceDevice = _id(0x6e);
        tB.srcDevice = requesterDevice;
        tB.anonStreamSrc = requesterDevice;
        tA.srcDevice = sourceDevice;
        tB.routes[sourceDevice.hex] = tA;
        final data = _rnd(600000, 2805);
        final cid = await advertiseFromA(data, name: 'queued-reoffer.bin');
        final manifest = ContentManifest.fromBytes('queued-reoffer.bin', data);
        await sA.storeFile(cid, data, name: manifest.name);
        await sA.storeFile(
          'mf:$cid',
          Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
        );
        await mA.dispose();
        mA = MessagingService(
          tA,
          sA,
          contentPacing: Duration.zero,
          plainFileStream: true,
        )..start();
        expect(mA.identityOfDevice(requesterDevice), isNull);
        tB.holdReoffers = true;
        tA.dropAckFrames = mode == 'lost-ack';
        final enqueueStarted = Completer<void>(),
            releaseEnqueue = Completer<void>();
        final heldRatchet = mode == 'cancel-ratchet'
            ? _HeldReofferRatchet()
            : null;
        if (heldRatchet != null) mB.ratchet = heldRatchet;
        if (mode == 'cancel-enqueue') {
          tB.beforeSend = (bytes) async {
            if (WireEnvelope.decode(bytes).kind == WireKind.contentReoffer) {
              enqueueStarted.complete();
              await releaseEnqueue.future;
            }
          };
        }
        final got = mode.startsWith('cancel') || mode == 'dispose'
            ? null
            : mB.contentReceived.firstWhere((e) => e.contentId == cid);
        expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
        if (heldRatchet != null) {
          try {
            await heldRatchet.entered.future.timeout(
              const Duration(seconds: 2),
            );
            expect(tB.heldReoffers, isEmpty);
            expect(tB.openStreamAttemptCount, 1);
            await mB
                .cancelContentDownload(cid)
                .timeout(const Duration(seconds: 2));
          } finally {
            heldRatchet.release.complete();
          }
          await Future<void>.delayed(Duration.zero);
          expect(tB.heldReoffers, isEmpty);
          expect(tB.openStreamAttemptCount, 1);
          return;
        }
        if (mode == 'cancel-enqueue') {
          await enqueueStarted.future.timeout(const Duration(seconds: 2));
        } else {
          await Future.doWhile(() async {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            return tB.heldReoffers.isEmpty;
          }).timeout(const Duration(seconds: 2));
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(
          tB.openStreamAttemptCount,
          1,
          reason:
              'local enqueue is not proof that the source relearned the device',
        );
        final fid = WireEnvelope.decode(
          tB.sentPayloads.lastWhere(
            (bytes) =>
                WireEnvelope.decode(bytes).kind == WireKind.contentReoffer,
          ),
        ).frameId!;
        final unrelated = _id(0x70);
        await sB.upsertContact(
          Contact(nodeId: unrelated, status: ContactStatus.accepted),
        );
        for (final receipt in [
          InboundMessage(
            src: unrelated,
            payload: WireEnvelope.ack(fid).encode(),
            provenance: SenderProvenance.sessionPeer,
          ),
          InboundMessage(
            src: a,
            srcDevice: _id(0x71),
            payload: WireEnvelope.ack(fid).encode(),
            provenance: SenderProvenance.sessionPeer,
          ),
          InboundMessage(
            src: a,
            srcDevice: sourceDevice,
            payload: WireEnvelope.ack(fid).encode(),
            provenance: SenderProvenance.claimed,
          ),
          InboundMessage(
            src: a,
            srcDevice: sourceDevice,
            payload: WireEnvelope.ack('reoffer:stale-receipt').encode(),
            provenance: SenderProvenance.sessionPeer,
          ),
        ]) {
          tB._in.add(receipt);
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(
          tB.openStreamAttemptCount,
          1,
          reason:
              'another peer, sibling, unproven delivery, or stale id cannot release a retry',
        );
        if (mode.startsWith('cancel') || mode == 'dispose') {
          if (mode.startsWith('cancel')) {
            await mB
                .cancelContentDownload(cid)
                .timeout(const Duration(seconds: 1));
          } else {
            await mB.dispose().timeout(const Duration(seconds: 1));
          }
          tB.releaseReoffers();
          if (!releaseEnqueue.isCompleted) releaseEnqueue.complete();
          await Future<void>.delayed(const Duration(milliseconds: 100));
          expect(tB.openStreamAttemptCount, 1);
          expect(await sB.loadFile(cid), isNull);
          return;
        }
        tB.releaseReoffers();
        await got!.timeout(const Duration(seconds: 4));
        expect(mA.identityOfDevice(requesterDevice), b);
        expect(await sB.loadFile(cid), data);
        expect(tB.openStreamAttemptCount, 2);
      },
    );
  }

  for (final range in [false, true]) {
    for (final change in [
      'open',
      'compact',
      'credit',
      'error',
      'stall',
      'legacy',
    ]) {
      test(
        'receiver revokes direct file access at $change, range=$range',
        () async {
          await mA.dispose();
          await mB.dispose();
          final writes = tB.directWrites = BytesBuilder();
          final pending = Completer<bool>();
          final legacy = change == 'legacy';
          if (legacy) {
            tA.wrapAcceptedP2P = (stream) => _LegacyOffsetParser(stream, () {});
          }
          // Legacy peers require two requests and send no credit ACKs.
          final limit = legacy ? 96 : 48 + 4 * 8;
          var allowed = true;
          final compact = change == 'compact';
          final revokeAtOpen = change == 'open' || compact;
          if (revokeAtOpen) {
            tB.beforeP2POpen = () async {
              allowed = false;
            };
          }
          mA = MessagingService(
            tA,
            sA,
            contentPacing: Duration.zero,
            p2pStreamAllowed: (_) async => true,
          )..start();
          mB = MessagingService(
            tB,
            sB,
            contentPacing: Duration.zero,
            streamRangeEnabled: range,
            streamRangeParallelism: range ? 1 : null,
            streamRangeTargetBytes: 1024 * 1024,
            streamPullMaxAttempts: 1,
            p2pStreamAllowed: (_) async {
              if (writes.length >= limit) {
                if (change == 'stall') return pending.future;
                allowed = false;
                if (change == 'error') throw StateError('policy offline');
              }
              return allowed;
            },
          )..start();
          final data = _rnd(1000000, 471);
          const name = 'receiver.bin';
          if (compact) tA.peer = null;
          final cid = await advertiseFromA(data, name: name);
          if (compact) {
            tA.peer = tB;
            await mB.deliverInbound(
              InboundMessage(
                src: a,
                payload: contentManifestEnvelope(
                  jsonEncode({
                    'ref': 1,
                    'id': cid,
                    'name': name,
                    'size': data.length,
                  }),
                ).encode(),
                provenance: SenderProvenance.sessionPeer,
              ),
            );
          }
          final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
          expect(
            await mB.downloadContent(a, cid),
            ContentDownloadResult.started,
          );
          await got.timeout(const Duration(seconds: 8));
          pending.complete(true);
          await pumpEventQueue();
          expect(writes.length, revokeAtOpen ? 0 : limit);
          expect(tB.p2pOpenedStreamCount, legacy ? 2 : 1);
          expect(tB.openStreamAttemptCount, compact ? 2 : 1);
          expect(await sB.loadFile(cid), data);
        },
      );
    }
  }

  test('cancel during direct file recheck ignores late approval', () async {
    await mB.dispose();
    final writes = tB.directWrites = BytesBuilder();
    final checking = Completer<void>();
    final decision = Completer<bool>();
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      streamRangeEnabled: false,
      p2pStreamAllowed: (_) async {
        if (tB.p2pOpenedStreamCount == 0) return true;
        if (!checking.isCompleted) checking.complete();
        return decision.future;
      },
    )..start();
    final cid = await advertiseFromA(_rnd(1000000, 472));
    expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
    await checking.future.timeout(const Duration(seconds: 2));
    await mB.cancelContentDownload(cid).timeout(const Duration(seconds: 1));
    decision.complete(true);
    await pumpEventQueue();
    expect(writes.length, 0);
    expect(tB.localP2PStreamCloses, 1);
    expect(tB.openStreamAttemptCount, 0);
    expect(await sB.loadFile(cid), isNull);
  });

  test('P2P policy allowed: bulk download opens direct stream first', () async {
    await mA.dispose();
    await mB.dispose();
    mA = MessagingService(
      tA,
      sA,
      contentPacing: Duration.zero,
      plainFileStream: true,
      p2pStreamAllowed: (_) async => true,
    )..start();
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
      p2pStreamAllowed: (_) async => true,
    )..start();

    final data = _rnd(180000, 71);
    final cid = await advertiseFromA(data, name: 'p2p.bin');
    final got = mB.contentReceived.first;

    expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
    await got.timeout(const Duration(seconds: 20));

    expect(await sB.loadFile(cid), data);
    expect(tB.p2pOpenStreamAttemptCount, greaterThanOrEqualTo(1));
    expect(
      tB.openStreamAttemptCount,
      0,
      reason: 'allowed P2P should not fall back to anonymous stream',
    );
  });

  for (final stalled in [true, false]) {
    test('direct file stream falls back when its first open '
        '${stalled ? 'stalls' : 'throws'}', () async {
      await mB.dispose();
      mB = MessagingService(
        tB,
        sB,
        contentPacing: Duration.zero,
        p2pStreamAllowed: (_) async => true,
        streamRequestTimeout: const Duration(milliseconds: 100),
      )..start();
      final data = _rnd(180000, 72);
      final cid = await advertiseFromA(data, name: 'direct-fallback.bin');
      final gate = Completer<void>();
      tB.beforeP2POpen = () async {
        if (stalled) {
          await gate.future;
        } else {
          throw StateError('direct route lost');
        }
      };
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });

      final got = Completer<void>();
      final received = mB.contentReceived
          .where((event) => event.contentId == cid)
          .listen((_) {
            if (!got.isCompleted) got.complete();
          });
      addTearDown(received.cancel);
      expect(
        await mB.downloadContent(a, cid).timeout(const Duration(seconds: 2)),
        ContentDownloadResult.started,
      );
      await got.future.timeout(const Duration(seconds: 4));
      expect(await sB.loadFile(cid), data);
      expect(tB.p2pOpenStreamAttemptCount, 1);
      expect(tB.openStreamAttemptCount, 1);

      if (stalled) {
        expect(tB.p2pOpenedStreamCount, 0);
        gate.complete();
        await Future<void>.delayed(Duration.zero);
        expect(tB.localP2PStreamCloses, 1);
      }
    });
  }

  // Audit X/V-01, the serving half. Unlike a datagram piece serve — whose
  // bytes go to the NAMED node, so a spoofer spends our bandwidth and receives
  // nothing — whoever opened this stream is holding the other end of it.
  // Whoever we serve here is whoever gets the file, so the direct lane, which
  // is the one where veil actually knows the answer, must consult it.
  test(
    'a realtime-only device proof permits the contact file stream',
    () async {
      await mA.dispose();
      final realtimeA = _RealtimeStreamLink(a);
      tA = realtimeA;
      tA.peer = tB;
      tB.peer = tA;
      mA = MessagingService(
        tA,
        sA,
        contentPacing: Duration.zero,
        plainFileStream: true,
      )..start();
      final bDevice = _id(0x2D);
      tB.anonStreamSrc = bDevice;
      // A legacy request under the transport address must not hide consent
      // granted to the identity once the device has proven that relationship.
      await sA.upsertContact(
        Contact(nodeId: bDevice, status: ContactStatus.pendingIncoming),
      );
      // No ordinary B frame names this device. The sole evidence arrives on
      // the separate call-control lane, as when a fresh app receives a call
      // and then offers a file to that contact's second device.
      expect(tB.srcDevice, isNull);
      final call = Completer<void>();
      mA.onCallSignal = (_, _) => call.complete();
      realtimeA.realtimeInbound.add(
        InboundMessage(
          src: b,
          srcDevice: bDevice,
          provenance: SenderProvenance.sessionPeer,
          payload: WireEnvelope.callSignal(
            const CallSignal(
              callId: 'before-file',
              type: CallSignalType.offer,
            ).encode(),
          ).encode(),
        ),
      );
      await call.future.timeout(const Duration(milliseconds: 500));
      final bytes = _rnd(90000, 97);
      final cid = await advertiseFromA(bytes, name: 'after-call.bin');
      final received = mB.contentReceived.first;
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      await received.timeout(const Duration(seconds: 3));
      expect(await sB.loadFile(cid), bytes);
    },
  );

  for (final refusal in ['revoked', 'verifier-error', 'queued-old-proof']) {
    test(
      'a $refusal device proof cannot spend accepted or stale own grants',
      () async {
        final device = _id(0x2d);
        tB.srcDevice = device;
        tB.anonStreamSrc = device;
        await mB.sendText(a, 'authenticated device before revocation');
        await Future<void>.delayed(Duration.zero);
        expect(mA.identityOfDevice(device), b);
        expect(mA.deviceProofAllowed(b, device), isTrue);
        final data = _rnd(90000, 4100);
        final cid = await advertiseFromA(data, name: 'device-proof.bin');
        await sA.upsertContact(
          Contact(nodeId: device, status: ContactStatus.accepted),
        );
        mA.isOwnDevice = (peer) async =>
            peer == device; // a stale secondary grant
        tA.deviceProofActive = false;
        tA.refuseDeviceProofCheck = refusal == 'verifier-error';
        if (refusal == 'queued-old-proof') {
          await mB.sendText(
            a,
            'previously verified frame drained after revocation',
          );
          await Future<void>.delayed(Duration.zero);
        }
        expect(
          mA.identityOfDevice(device),
          b,
          reason: 'historical evidence remains',
        );
        expect(mA.deviceProofAllowed(b, device), isFalse);
        final stream = (await tB.openStream(a))!;
        try {
          await stream.write(
            Uint8List(48)..setAll(0, [
              for (var i = 0; i < cid.length; i += 2)
                int.parse(cid.substring(i, i + 2), radix: 16),
            ]),
          );
          expect(
            await stream.read(maxBytes: 4).timeout(const Duration(seconds: 2)),
            isEmpty,
          );
        } finally {
          await stream.close();
        }
        tA.deviceProofActive = true;
        tA.refuseDeviceProofCheck = false;
        final got = mB.contentReceived.firstWhere(
          (event) => event.contentId == cid,
        );
        expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
        await got.timeout(const Duration(seconds: 5));
        expect(await sB.loadFile(cid), data);
      },
    );
  }

  test(
    'revocation during a source read stops the next plaintext block',
    () async {
      final device = _id(0x2d);
      tB.srcDevice = device;
      tB.anonStreamSrc = device;
      await mB.sendText(a, 'authenticated device before blocked read');
      await Future<void>.delayed(Duration.zero);
      expect(mA.deviceProofAllowed(b, device), isTrue);
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      final data = _rnd(600000, 4101);
      var revokeOnRead = false;
      final cid = (await mA.sendFileStreaming(
        b,
        'revoked-read.bin',
        data.length,
        (offset, length) async {
          if (revokeOnRead) tA.deviceProofActive = false;
          return Uint8List.sublistView(
            data,
            offset,
            min(offset + length, data.length),
          );
        },
        close: () async {},
      ))!;
      revokeOnRead = true;
      final stream = (await tB.openStream(a))!;
      final received = BytesBuilder(copy: false);
      try {
        await stream.write(
          Uint8List(48)..setAll(0, [
            for (var i = 0; i < cid.length; i += 2)
              int.parse(cid.substring(i, i + 2), radix: 16),
          ]),
        );
        while (true) {
          final bytes = await stream
              .read(maxBytes: 256 * 1024)
              .timeout(const Duration(seconds: 2));
          if (bytes.isEmpty) break;
          received.add(bytes);
        }
      } finally {
        await stream.close();
      }
      expect(
        tA.deviceProofActive,
        isFalse,
        reason: 'the revoke must happen during the serve read',
      );
      expect(_containsSlice(received.takeBytes(), data), isFalse);
    },
  );
  test(
    'a contact\'s DEVICE is served the file its identity was offered',
    () async {
      // Veil answers every anonymous stream at the opener's device address, so
      // the serving side sees B's device, not B. Measured on the stand as
      // `stream-serve DENIED … (not accepted, no group grant)` for every pull
      // between two identities with their own device keys.
      final bDevice = _id(0x2D);
      tB.anonStreamSrc = bDevice;

      // CONTROL: A has never seen B's device prove whose it is — a stranger's
      // id, and the serve is refused.
      final first = _rnd(90000, 91);
      final firstCid = await advertiseFromA(first, name: 'unproven-device.bin');
      await mB.downloadContent(a, firstCid);
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(await sB.loadFile(firstCid), isNull);

      // B's frames now name the device they come from, which is how A learns
      // the pair; the same pull is then served.
      tB.srcDevice = bDevice;
      await mB.sendText(a, 'hello from my device');
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(mA.identityOfDevice(bDevice), b);
      final data = _rnd(90000, 92);
      final cid = await advertiseFromA(data, name: 'proven-device.bin');
      final got = mB.contentReceived.first;
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      await got.timeout(const Duration(seconds: 20));
      expect(await sB.loadFile(cid), data);
    },
  );

  test('a pull goes to the DEVICE that offered the file', () async {
    // An identity publishes its stream address under ONE of its devices, so a
    // pull addressed to the identity lands on whichever sibling holds it.
    // Measured on the stand: every pull of a file a second device sent was
    // answered UNSERVED by the first. The offer names the device it came from.
    final aDevice = _id(0x1D);
    tB.routes[aDevice.hex] = tA;

    // CONTROL: no device named — the pull goes to the identity.
    final plain = _rnd(90000, 93);
    final plainCid = await advertiseFromA(plain, name: 'no-device.bin');
    final gotPlain = mB.contentReceived.first;
    expect(
      await mB.downloadContent(a, plainCid),
      ContentDownloadResult.started,
    );
    await gotPlain.timeout(const Duration(seconds: 20));
    expect(tB.openStreamAttemptsByPeer[aDevice.hex], isNull);
    expect(tB.openStreamAttemptsByPeer[a.hex], greaterThan(0));
    expect(tB.warmedPeers, contains(a.hex));

    // The offer now arrives from A's device: the pull follows it there.
    tA.srcDevice = aDevice;
    tB.openStreamAttemptsByPeer.clear();
    tB.warmedPeers.clear();
    final data = _rnd(90000, 94);
    final cid = await advertiseFromA(data, name: 'from-device.bin');
    final got = mB.contentReceived.first;
    expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
    await got.timeout(const Duration(seconds: 20));
    expect(await sB.loadFile(cid), data);
    expect(tB.openStreamAttemptsByPeer[aDevice.hex], greaterThan(0));
    expect(tB.warmedPeers, contains(aDevice.hex));
    expect(tB.warmedPeers, isNot(contains(a.hex)));
    expect(
      tB.openStreamAttemptsByPeer[a.hex],
      isNull,
      reason: 'the identity address may name a sibling without the bytes',
    );
  });

  test(
    'a plaintext pull warms the offering device rather than its identity',
    () async {
      final device = _id(0x1D);
      tA.srcDevice = device;
      tB.routes[device.hex] = tA;
      final data = _rnd(180000, 95);
      final cid = await advertiseFromA(data, name: 'warm-device.bin');
      final got = mB.contentReceived.firstWhere(
        (event) => event.contentId == cid,
      );
      final pieces = <int, Uint8List>{};
      tB.warmedPeers.clear();

      expect(
        await mB.downloadContentToFile(
          a,
          cid,
          'warm-device.bin',
          write: (offset, bytes) async =>
              pieces[offset] = Uint8List.fromList(bytes),
          close: () async {},
        ),
        ContentDownloadResult.started,
      );
      await got.timeout(const Duration(seconds: 20));
      final received = BytesBuilder();
      for (final offset in pieces.keys.toList()..sort()) {
        received.add(pieces[offset]!);
      }
      expect(received.takeBytes(), data);
      expect(tB.openStreamAttemptsByPeer[device.hex], greaterThan(0));
      expect(tB.warmedPeers, contains(device.hex));
      expect(tB.warmedPeers, isNot(contains(a.hex)));
    },
  );

  test('resume warms distinct offering devices of the same identity', () async {
    final devices = [_id(0x1D), _id(0x1E)];
    final contentIds = <String>[];
    for (var i = 0; i < devices.length; i++) {
      tA.srcDevice = devices[i];
      contentIds.add(await advertiseFromA(_rnd(90000, 96 + i)));
    }
    // Queue both intents while their holder is unreachable. Stream opens and
    // fallback datagrams fail locally; the durable choices remain pending.
    tB.peer = null;
    for (final cid in contentIds) {
      await mB.downloadContent(a, cid);
    }
    expect(await mB.pendingAutoResumeContentIds(), containsAll(contentIds));
    tB.warmedPeers.clear();
    await mB.reconcileOnConnect();
    await Future<void>.delayed(Duration.zero);
    expect(tB.warmedPeers, containsAll(devices.map((device) => device.hex)));
    expect(tB.warmedPeers, hasLength(2));
    expect(tB.warmedPeers, isNot(contains(a.hex)));
  });

  test('a file my other device sent is pulled from that device', () async {
    // B and A are two devices of identity X. A sent a file to someone else;
    // B holds the mirrored message, whose source is X — its OWN identity,
    // which is no contact and which this very device answers to. The stand
    // said `no live offer` for every such file.
    // As production builds them: the direct lane's accept loop runs, the
    // contact policy says no — my own device goes direct regardless.
    await mA.dispose();
    await mB.dispose();
    mA = MessagingService(
      tA,
      sA,
      contentPacing: Duration.zero,
      plainFileStream: true,
      p2pStreamAllowed: (_) async => false,
    )..start();
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
      p2pStreamAllowed: (_) async => false,
    )..start();
    final identity = _id(0x77);
    final carol = _StreamLink(_id(0x33));
    tA.routes[carol.nodeIdSync.hex] = carol;
    await sA.upsertContact(
      Contact(nodeId: carol.nodeIdSync, status: ContactStatus.accepted),
    );
    final data = _rnd(90000, 95);
    await mA.sendFileStreaming(
      carol.nodeIdSync,
      'from-my-other-device.bin',
      data.length,
      (o, l) async => Uint8List.sublistView(data, o, o + l),
      close: () async {},
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final cid = ContentManifest.fromBytes(
      'from-my-other-device.bin',
      data,
    ).contentId;
    mB.selfIdentityHex = () async => identity.hex;
    mB.isOwnDevice = (p) async => p == a || p == identity;
    mA.isOwnDevice = (p) async => p == b || p == identity;

    expect(await mB.inspectDirectPullPolicy(a), isTrue);
    expect(await mB.inspectDirectPullPolicy(carol.nodeIdSync), isFalse);

    // CONTROL: this device does not know its siblings — nothing to ask.
    expect(
      await mB.downloadContentFromAny([identity], cid),
      ContentDownloadResult.noOffer,
    );
    expect(await sB.loadFile(cid), isNull);

    mB.myOtherDevices = () async => [a];
    expect(
      await mB.downloadContentFromAny([identity], cid),
      ContentDownloadResult.started,
    );
    expect(await sB.loadFile(cid), data);
    // ...and no chat with the sibling appeared for it: the file belongs to
    // the conversation its message is in, not to the device it came from.
    expect(
      (await sB.loadMessages(
        a.hex,
      )).where((m) => (m.fileContentId ?? m.fileId) == cid),
      isEmpty,
    );
  });

  test('an offer the user has not opened is acknowledged as received', () async {
    // The ack used to wait for the download, so the sender kept re-offering an
    // untouched file for as long as it stayed `sent`: 174 manifests in two
    // minutes on the stand for three such files.
    final data = _rnd(90000, 96);
    final cid = await advertiseFromA(data, name: 'not-opened.bin');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await sB.loadFile(cid), isNull, reason: 'nobody downloaded it');
    final sent = (await sA.loadMessages(
      b.hex,
    )).where((m) => (m.fileContentId ?? m.fileId) == cid);
    expect(sent, isNotEmpty);
    expect(sent.first.status, MessageStatus.delivered);
  });

  test(
    'an offer from a contact\'s DEVICE is acknowledged at that device',
    () async {
      // Addressed to the identity, the ack lands wherever routing points; a
      // sibling that sent the offer keeps re-sending it.
      final aDevice = _id(0x1E);
      tB.routes[aDevice.hex] = tA;
      tA.srcDevice = aDevice;
      final data = _rnd(90000, 97);
      final cid = await advertiseFromA(data, name: 'ack-the-device.bin');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final msgId = (await sA.loadMessages(
        b.hex,
      )).firstWhere((m) => (m.fileContentId ?? m.fileId) == cid).id;
      final ackWire = WireEnvelope.ack(msgId).encode();
      final ackedTo = [
        for (var i = 0; i < tB.sentPayloads.length; i++)
          if (_sameBytes(tB.sentPayloads[i], ackWire)) tB.sentTo[i],
      ];
      expect(ackedTo, contains(aDevice.hex));
      expect(ackedTo, isNot(contains(a.hex)));
    },
  );

  test('a text to a contact not yet accepted is refused out loud', () async {
    // The chat screen offers no composer here, but the API and the debug hook
    // do, and they answered "ok" for a message that was never stored or sent.
    final pending = _id(0x44);
    await sA.upsertContact(
      Contact(nodeId: pending, status: ContactStatus.pendingOutgoing),
    );
    expect(await mA.sendText(pending, 'too early'), isFalse);
    expect(await sA.loadMessages(pending.hex), isEmpty);
    expect(await mA.sendText(b, 'accepted'), isTrue, reason: 'control');
  });

  test('a direct stream open that proves nothing is not served', () async {
    await mA.dispose();
    await mB.dispose();
    mA = MessagingService(
      tA,
      sA,
      contentPacing: Duration.zero,
      plainFileStream: true,
      p2pStreamAllowed: (_) async => true,
    )..start();
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
      p2pStreamAllowed: (_) async => true,
    )..start();

    // Record what the SERVER actually puts on the wire. Asserting on the
    // sender's decision rather than on the receiver's outcome is what makes
    // this a test of the gate and not of a retry loop.
    final servedBytes = BytesBuilder();
    for (var i = 0; i < 12; i++) {
      tA.acceptStreamWrappers.add((s) => _RecordingStream(s, servedBytes));
    }

    // THE CONTROL, first: with the open authenticated — which is what both of
    // veil's open paths report today — the file streams over the direct lane.
    // Without this, a gate that refused every direct open would look correct.
    final honest = _rnd(120000, 73);
    final honestCid = await advertiseFromA(honest, name: 'p2p-proven.bin');
    final got = mB.contentReceived.first;
    expect(
      await mB.downloadContent(a, honestCid),
      ContentDownloadResult.started,
    );
    await got.timeout(const Duration(seconds: 20));
    expect(await sB.loadFile(honestCid), honest);
    expect(
      servedBytes.length,
      greaterThan(0),
      reason: 'the control has to show bytes actually leaving the sender',
    );
    expect(
      tB.openStreamAttemptCount,
      0,
      reason: 'the control must have been served over the DIRECT lane',
    );

    // THE FINDING: same peer, same policy, same everything — only the evidence
    // behind the initiator's name is gone. Whoever opened this stream is
    // holding the other end of it, so serving it hands the file to whoever
    // asked, not to the contact they named.
    servedBytes.clear();
    tA.p2pOpenProvenance = SenderProvenance.claimed;
    final secret = _rnd(120000, 74);
    final secretCid = await advertiseFromA(secret, name: 'p2p-unproven.bin');
    await mB.downloadContent(a, secretCid);
    await Future<void>.delayed(const Duration(seconds: 3));

    expect(
      servedBytes.length,
      0,
      reason: 'an unauthenticated direct open was served the file anyway',
    );
    expect(await sB.loadFile(secretCid), isNull);
    expect(tB.openStreamAttemptCount, 0);
    expect(
      tB.p2pOpenStreamAttemptCount,
      greaterThanOrEqualTo(1),
      reason: 'the refusal has to be the gate, not a stream that never opened',
    );
  });

  test(
    'P2P policy denied: bulk download uses anonymous stream fallback',
    () async {
      final data = _rnd(180000, 72);
      final cid = await advertiseFromA(data, name: 'anon.bin');
      final got = mB.contentReceived.first;

      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      await got.timeout(const Duration(seconds: 20));

      expect(await sB.loadFile(cid), data);
      expect(tB.p2pOpenStreamAttemptCount, 0);
      expect(tB.openStreamAttemptCount, greaterThanOrEqualTo(1));
    },
  );

  test(
    'STREAM download resolves oversized manifest refs over a reliable stream',
    () async {
      const pieces = 96;
      final size = ContentManifest.defaultPieceSize * pieces + 123;
      final data = Uint8List(size);
      for (var i = 0; i < data.length; i++) {
        data[i] = (i * 31 + 7) & 0xff;
      }
      final cid = ContentManifest.fromBytes('manifest-ref.bin', data).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      await mA.sendFileStreaming(
        b,
        'manifest-ref.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final manifestBodies = [
        for (final payload in tA.sentPayloads)
          if (WireEnvelope.decode(payload).kind == WireKind.contentManifest)
            jsonDecode(WireEnvelope.decode(payload).body),
      ];
      expect(manifestBodies, isNotEmpty);
      expect(
        manifestBodies.whereType<Map>().any((j) => j['ref'] == 1),
        isTrue,
        reason: 'the full hash list is too large for one auth-deliver frame',
      );
      expect(
        manifestBodies.whereType<Map>().any((j) => j.containsKey('ph')),
        isFalse,
        reason: 'oversized manifests must not be sent inline',
      );

      final got = mB.contentReceived.first;
      final r = await mB.downloadContent(a, cid);
      expect(r, ContentDownloadResult.started);
      final ev = await got.timeout(const Duration(seconds: 20));
      expect(ev.contentId, cid);
      expect(await sB.loadFile(cid), data);
      expect(
        tB.openedStreamCount,
        greaterThan(1),
        reason:
            'receiver first resolves the manifest, then opens range streams',
      );
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'STREAM range pull coalesces adjacent pieces into wider streams',
    () async {
      await mA.dispose();
      await mB.dispose();
      mA = MessagingService(
        tA,
        sA,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamRangeParallelism: 6,
        streamRangeTargetBytes: ContentManifest.defaultPieceSize * 4,
      )..start();
      mB = MessagingService(
        tB,
        sB,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamRangeParallelism: 6,
        streamRangeTargetBytes: ContentManifest.defaultPieceSize * 4,
      )..start();

      final size = ContentManifest.defaultPieceSize * 5 + 123;
      final data = _rnd(size, 31);
      final cid = ContentManifest.fromBytes(
        'coalesced-range.bin',
        data,
      ).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      await mA.sendFileStreaming(
        b,
        'coalesced-range.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      await got.timeout(const Duration(seconds: 20));

      expect(await sB.loadFile(cid), data);
      expect(
        tB.openedStreamCount,
        lessThanOrEqualTo(2),
        reason:
            'six verified pieces should be fetched as two contiguous range streams',
      );
    },
  );

  test(
    'STREAM range disabled falls back to one sequential reliable stream',
    () async {
      await mA.dispose();
      await mB.dispose();
      mA = MessagingService(
        tA,
        sA,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamRangeEnabled: false,
      )..start();
      mB = MessagingService(
        tB,
        sB,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamRangeEnabled: false,
      )..start();

      final data = _rnd(ContentManifest.defaultPieceSize * 4 + 12345, 33);
      final cid = ContentManifest.fromBytes(
        'single-stream-control.bin',
        data,
      ).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      await mA.sendFileStreaming(
        b,
        'single-stream-control.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      await got.timeout(const Duration(seconds: 20));

      expect(await sB.loadFile(cid), data);
      expect(
        tB.openedStreamCount,
        1,
        reason:
            'range-disabled diagnostics must use one long stream, not '
            'parallel or sequential range streams',
      );
    },
  );

  test(
    'STREAM range pull fills a slow per-stream channel in parallel',
    () async {
      await mA.dispose();
      await mB.dispose();
      mA = MessagingService(
        tA,
        sA,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamRangeParallelism: 3,
        streamRangeTargetBytes: ContentManifest.defaultPieceSize,
      )..start();
      mB = MessagingService(
        tB,
        sB,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamRangeParallelism: 3,
        streamRangeTargetBytes: ContentManifest.defaultPieceSize,
      )..start();
      final data = _rnd(720000, 37); // 3 pieces at the default 256 KiB.
      final cid = ContentManifest.fromBytes('slow-range.bin', data).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      await mA.sendFileStreaming(
        b,
        'slow-range.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final gated = <_GateWriteStream>[];
      final allBlocked = Completer<void>();
      for (var i = 0; i < 3; i++) {
        tA.acceptStreamWrappers.add(
          (stream) => _GateWriteStream(
            stream,
            chunkBytes: 16 * 1024,
            onBlocked: (gate) {
              gated.add(gate);
              if (gated.length >= 3 && !allBlocked.isCompleted) {
                allBlocked.complete();
              }
            },
          ),
        );
      }

      final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      await allBlocked.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () => throw TimeoutException(
          'range pull did not start three gated streams in parallel',
        ),
      );
      expect(
        tB.openedStreamCount,
        greaterThanOrEqualTo(3),
        reason:
            'piece-range workers should all open before any gated stream drains',
      );
      for (final gate in gated) {
        gate.release();
      }
      await got.timeout(const Duration(seconds: 20));

      expect(await sB.loadFile(cid), data);
    },
  );

  test('a range resumes promptly when a credit write times out', () async {
    await mB.dispose();
    const idle = Duration(seconds: 3);
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
      streamRangeParallelism: 1,
      streamRangeTargetBytes: 1024 * 1024,
      streamPayloadIdleTimeout: idle,
    )..start();

    final data = _rnd(400000, 55);
    final cid = await advertiseFromA(data, name: 'credit-write-timeout.bin');
    final sinceTimeout = Stopwatch();
    tB.openStreamWrappers.add(
      (stream) => _TimeoutCreditStream(stream, sinceTimeout.start),
    );
    final retryDelay = Completer<Duration>();
    tB.beforeStreamOpen = (_) async {
      if (sinceTimeout.isRunning && !retryDelay.isCompleted) {
        retryDelay.complete(sinceTimeout.elapsed);
      }
    };

    final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
    received.ignore();
    expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
    final delay = await retryDelay.future.timeout(const Duration(seconds: 8));
    await received.timeout(const Duration(seconds: 8));
    expect(delay, lessThan(idle), reason: 'the read error is already known');
    expect(await sB.loadFile(cid), data);
  });

  test('STREAM range pull resumes a partially read range stream', () async {
    await mB.dispose();
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
      streamPayloadIdleTimeout: const Duration(milliseconds: 120),
      streamPullMaxAttempts: 4,
    )..start();

    // The first accepted range stream delivers manifest + part of the payload,
    // then blackholes without EOF. The receiver should keep the partial range
    // bytes and reopen with a byte resume offset instead of re-fetching from 0.
    tA.acceptStreamWrappers.add(
      (stream) => _BlackholeWriteStream(stream, passBytes: 380 * 1024),
    );

    final data = _rnd(700000, 39); // 3 pieces, one coalesced range by default.
    final cid = ContentManifest.fromBytes('range-resume.bin', data).contentId;
    final serveOffsets = <int>[];
    await mB.setFileDownloadPolicy(
      mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
    );
    await mA.sendFileStreaming(b, 'range-resume.bin', data.length, (
      o,
      l,
    ) async {
      serveOffsets.add(o);
      return Uint8List.sublistView(data, o, o + l);
    }, close: () async {});
    serveOffsets.clear(); // ignore manifest hashing reads.
    await Future<void>.delayed(const Duration(milliseconds: 80));

    final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
    expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
    await got.timeout(const Duration(seconds: 8));

    expect(await sB.loadFile(cid), data);
    expect(
      tB.openedStreamCount,
      greaterThanOrEqualTo(2),
      reason: 'receiver must reopen a fresh stream after payload idle',
    );
    expect(
      serveOffsets.where((offset) => offset == 0).length,
      1,
      reason: 'range resume should continue from the partial byte offset',
    );
  });

  test(
    'a failed coalesced range saves its verified prefix before requeue',
    () async {
      await mB.dispose();
      mB = MessagingService(
        tB,
        sB,
        contentPacing: Duration.zero,
        streamPayloadIdleTimeout: const Duration(milliseconds: 120),
        streamRangeHedgeAfter: const Duration(seconds: 30),
        streamRangeParallelism: 2,
        streamRangeTargetBytes: 1024 * 1024,
        streamPullMaxAttempts: 1,
        p2pStreamAllowed: (_) async => false,
      )..start();
      const pieceSize = ContentManifest.defaultPieceSize;
      const name = 'range-requeue.bin';
      final data = _rnd(2 * pieceSize + 12345, 271);
      final cid = ContentManifest.fromBytes(name, data).contentId;
      final offsets = <int>[];
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      await mA.sendFileStreaming(b, name, data.length, (offset, length) async {
        offsets.add(offset);
        return Uint8List.sublistView(data, offset, offset + length);
      }, close: () async {});
      offsets.clear();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      tA.acceptStreamWrappers.add(
        (stream) => _BlackholeWriteStream(stream, passBytes: 350 * 1024),
      );
      final openingRetry = Completer<void>();
      final resume = Completer<void>();
      tB.beforeStreamOpen = (_) async {
        if (tB.openStreamAttemptCount == 2) {
          openingRetry.complete();
          await resume.future;
        }
      };
      final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      received.ignore();
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      try {
        await openingRetry.future.timeout(const Duration(seconds: 5));
        expect(
          await sB.readFileRange(cid, 0, pieceSize),
          data.sublist(0, pieceSize),
        );
        expect(await sB.hasFile(cid), isFalse);
      } finally {
        resume.complete();
      }
      await received.timeout(const Duration(seconds: 8));
      expect(await sB.loadFile(cid), data);
      expect(offsets.where((offset) => offset == 0), hasLength(1));
    },
  );

  test('STREAM range pull abandons a stalled stream early while the swarm '
      'is progressing', () async {
    await mB.dispose();
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
      // The absolute idle timeout is far beyond the test timeout: only the
      // stall detector (other workers received bytes while this stream sat
      // silent) can rescue the blackholed range in time.
      streamPayloadIdleTimeout: const Duration(seconds: 30),
      streamRangeStallAbandon: const Duration(milliseconds: 300),
      streamRangeHedgeAfter: const Duration(seconds: 60), // isolate stall
      // Explicit fanout keeps the single-source pull on the range-swarm path
      // (the default now prefers one sequential stream for one source).
      streamRangeParallelism: 3,
      streamRangeTargetBytes: ContentManifest.defaultPieceSize,
    )..start();

    // First accepted range stream delivers the manifest plus part of the
    // payload, then blackholes without EOF; the other range streams flow.
    tA.acceptStreamWrappers.add(
      (stream) => _BlackholeWriteStream(stream, passBytes: 100 * 1024),
    );

    final data = _rnd(700000, 61); // 3 pieces => 3 single-piece ranges.
    final cid = ContentManifest.fromBytes('range-stall.bin', data).contentId;
    await mB.setFileDownloadPolicy(
      mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
    );
    await mA.sendFileStreaming(
      b,
      'range-stall.bin',
      data.length,
      (o, l) async => Uint8List.sublistView(data, o, o + l),
      close: () async {},
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));

    final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
    expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
    // Well below the 30s idle timeout: only an early stall abandon + resume
    // can complete this in time.
    await got.timeout(const Duration(seconds: 10));

    expect(await sB.loadFile(cid), data);
    expect(
      tB.openedStreamCount,
      greaterThanOrEqualTo(4),
      reason: 'the stalled range must resume on a fresh stream',
    );
  });

  test('STREAM range pull hedges the last stalled in-flight range instead of '
      'waiting out its idle timeout', () async {
    await mB.dispose();
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
      // One coalesced range holds every piece, so when its stream stalls
      // there is no other worker to keep the swarm progress tick alive: the
      // idle worker must hedge the range on a fresh stream.
      streamPayloadIdleTimeout: const Duration(seconds: 30),
      streamRangeStallAbandon: const Duration(milliseconds: 300),
      streamRangeHedgeAfter: const Duration(milliseconds: 300),
      // Explicit fanout keeps the single-source pull on the range-swarm path.
      streamRangeParallelism: 3,
    )..start();

    tA.acceptStreamWrappers.add(
      (stream) => _BlackholeWriteStream(stream, passBytes: 100 * 1024),
    );

    final data = _rnd(700000, 67); // 3 pieces, one coalesced 700 KB range.
    final cid = ContentManifest.fromBytes('range-hedge.bin', data).contentId;
    await mB.setFileDownloadPolicy(
      mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
    );
    await mA.sendFileStreaming(
      b,
      'range-hedge.bin',
      data.length,
      (o, l) async => Uint8List.sublistView(data, o, o + l),
      close: () async {},
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));

    final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
    expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
    // The hedge verifies the range and releases the stalled original before
    // the original reaches its idle timeout.
    await got.timeout(const Duration(seconds: 10));

    expect(await sB.loadFile(cid), data);
    expect(
      tB.openedStreamCount,
      greaterThanOrEqualTo(2),
      reason: 'the stalled range must be duplicated on a hedge stream',
    );
  });

  test(
    'a hedge cannot abandon the original before verifying the same range',
    () async {
      await mB.dispose();
      mB = MessagingService(
        tB,
        sB,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamRangeStallAbandon: const Duration(milliseconds: 300),
        streamRangeHedgeAfter: const Duration(milliseconds: 1100),
        streamRangeParallelism: 2,
        streamRangeTargetBytes: 1024 * 1024,
      )..start();

      final data = _rnd(400000, 69);
      final cid = await advertiseFromA(data, name: 'same-range-hedge.bin');
      final originalBlocked = Completer<_GateWriteStream>();
      final hedgeBlocked = Completer<_GateWriteStream>();
      final gated = <_GateWriteStream>[];
      for (final blocked in [originalBlocked, hedgeBlocked]) {
        tA.acceptStreamWrappers.add((stream) {
          final gate = _GateWriteStream(
            stream,
            chunkBytes: 4096,
            passBytes: 100 * 1024,
            onBlocked: blocked.complete,
          );
          gated.add(gate);
          return gate;
        });
      }

      final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      received.ignore();
      final progress = <int>[];
      final subscription = mB.contentProgress
          .where((e) => e.contentId == cid)
          .listen((e) => progress.add(e.done));
      addTearDown(subscription.cancel);
      final downloading = mB.downloadContent(a, cid);
      try {
        final original = await originalBlocked.future.timeout(
          const Duration(seconds: 3),
        );
        await hedgeBlocked.future.timeout(const Duration(seconds: 3));
        // The hedge has supplied payload, but neither stream verified a piece.
        // Wait past the 500 ms poll of the early stall detector.
        await Future<void>.delayed(const Duration(milliseconds: 800));
        expect(tB.localStreamCloses, 0);
        expect(progress.where((bytes) => bytes > 0), isNotEmpty);
        expect(progress.every((bytes) => bytes <= 100 * 1024), isTrue);
        expect(await sB.hasFile(cid), isFalse);
        original.release();
        expect(await downloading, ContentDownloadResult.started);
        await received.timeout(const Duration(seconds: 3));
        expect(await sB.loadFile(cid), data);
        expect(tB.openedStreamCount, 2);
      } finally {
        for (final gate in gated) {
          gate.release();
        }
      }
    },
  );

  for (final originalRecovers in [false, true]) {
    test(
      originalRecovers
          ? 'a completed range closes a late stream from the second holder'
          : 'a range hedge uses a second holder and interrupts the stalled header',
      () async {
        final c = _id(3);
        final tC = _StreamLink(c)..peer = tB;
        tB.routes[c.hex] = tC;
        final sC = HiddenVolumeStorage(_mem());
        await sC.open(password: 'c', createIfMissing: true);
        final mC = MessagingService(tC, sC, contentPacing: Duration.zero)
          ..start();
        addTearDown(() async {
          await mC.dispose();
          await sC.close();
        });
        await sB.upsertContact(
          Contact(nodeId: c, status: ContactStatus.accepted),
        );
        await sC.upsertContact(
          Contact(nodeId: b, status: ContactStatus.accepted),
        );
        await mB.dispose();
        mB = MessagingService(
          tB,
          sB,
          contentPacing: Duration.zero,
          plainFileStream: true,
          streamRangeHedgeAfter: const Duration(milliseconds: 100),
          streamRangeParallelism: 3,
          streamRangeTargetBytes: 1024 * 1024,
        )..start();
        final data = _rnd(700000, 68);
        const name = 'range-second-holder.bin';
        final cid = await advertiseFromA(data, name: name);
        await mC.sendFileStreaming(
          b,
          name,
          data.length,
          (offset, length) async =>
              Uint8List.sublistView(data, offset, offset + length),
          close: () async {},
        );
        final offerWait = Stopwatch()..start();
        while (!(await sB.loadMessages(
              c.hex,
            )).any((m) => m.fileContentId == cid) &&
            offerWait.elapsed < const Duration(seconds: 2)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(
          (await sB.loadMessages(c.hex)).any((m) => m.fileContentId == cid),
          isTrue,
        );
        final originalBlocked = Completer<_GateWriteStream>();
        final hedgeStarted = Completer<void>();
        final releaseLateOpen = Completer<void>();
        if (originalRecovers) {
          tA.acceptStreamWrappers.add(
            (stream) => _GateWriteStream(
              stream,
              chunkBytes: 4 * 1024,
              onBlocked: originalBlocked.complete,
            ),
          );
          tB.beforeStreamOpen = (peer) async {
            if (peer != c) return;
            hedgeStarted.complete();
            await releaseLateOpen.future;
          };
          addTearDown(() {
            if (!releaseLateOpen.isCompleted) releaseLateOpen.complete();
          });
        } else {
          for (var i = 0; i < 2; i++) {
            tA.acceptStreamWrappers.add(
              (stream) => _BlackholeWriteStream(stream, passBytes: 0),
            );
          }
        }

        final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
        got.ignore();
        expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
        if (originalRecovers) {
          await hedgeStarted.future.timeout(const Duration(seconds: 3));
          (await originalBlocked.future).release();
        }
        await got.timeout(const Duration(seconds: 3));
        expect(tB.openStreamAttemptsByPeer, {a.hex: 1, c.hex: 1});
        expect(await sB.loadFile(cid), data);
        if (originalRecovers) {
          expect(tB.localStreamCloses, 1);
          releaseLateOpen.complete();
          final closing = Stopwatch()..start();
          while (tB.localStreamCloses != 2 &&
              closing.elapsed < const Duration(seconds: 2)) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        }
        expect(tB.localStreamCloses, 2);
      },
    );
  }

  test(
    'STREAM range pull keeps verified pieces and repairs damaged pieces',
    () async {
      await mB.dispose();
      mB = MessagingService(
        tB,
        sB,
        contentPacing: Duration.zero,
        streamRangeParallelism: 2,
        p2pStreamAllowed: (_) async => false,
      )..start();
      final data = _rnd(700000, 41); // 3 pieces at the default 256 KiB.
      final manifest = ContentManifest.fromBytes('partial-range.bin', data);
      final cid = manifest.contentId;
      await sB.storeFilePiece(
        cid,
        0,
        manifest.pieceCount,
        manifest.pieceSize,
        manifest.size,
        Uint8List.sublistView(data, 0, manifest.pieceLength(0)),
        name: manifest.name,
      );
      final damagedPiece = Uint8List.fromList(
        data.sublist(manifest.pieceSize, 2 * manifest.pieceSize),
      );
      damagedPiece[0] ^= 0xff;
      await sB.storeFilePiece(
        cid,
        1,
        manifest.pieceCount,
        manifest.pieceSize,
        manifest.size,
        damagedPiece,
        name: manifest.name,
      );
      expect(await sB.hasFile(cid), isFalse, reason: 'piece 2 is missing');

      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      final serveOffsets = <int>[];
      await mA.sendFileStreaming(b, 'partial-range.bin', data.length, (
        o,
        l,
      ) async {
        serveOffsets.add(o);
        return Uint8List.sublistView(data, o, o + l);
      }, close: () async {});
      serveOffsets.clear(); // ignore manifest hashing reads.
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      await got.timeout(const Duration(seconds: 20));

      expect(await sB.loadFile(cid), data);
      expect(
        serveOffsets,
        isNot(contains(0)),
        reason:
            'verified piece 0 was already stored and must not be re-fetched',
      );
      expect(
        serveOffsets,
        contains(ContentManifest.defaultPieceSize),
        reason: 'the damaged piece should be fetched again by range offset',
      );
    },
  );

  test(
    'download cancellation settles while its file flush is pending',
    () async {
      final bytes = _rnd(400000, 61);
      const name = 'held-finish.bin';
      final cid = ContentManifest.fromBytes(name, bytes).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      await mA.sendFileStreaming(
        b,
        name,
        bytes.length,
        (o, l) async => Uint8List.sublistView(bytes, o, o + l),
        close: () async {},
      );
      final flushing = Completer<void>();
      final release = Completer<void>();
      final closeStarted = Completer<void>();
      var wrote = 0;
      var cancelled = false;
      final cancelledSubscription = mB.contentDownloadCancelled.listen((id) {
        if (id == cid) cancelled = true;
      });
      final downloading = mB.downloadContentToFile(
        a,
        cid,
        '/virtual/held-finish.bin',
        write: (_, piece) async {
          wrote += piece.length;
        },
        flush: () async {
          flushing.complete();
          await release.future;
        },
        close: () async {
          closeStarted.complete();
          await release.future;
        },
      );
      Future<String?>? cancelling;
      try {
        await flushing.future.timeout(const Duration(seconds: 5));
        expect(wrote, bytes.length);
        cancelling = mB.cancelContentDownload(cid);
        await closeStarted.future.timeout(const Duration(seconds: 5));
        expect(await cancelling.timeout(const Duration(seconds: 4)), isNull);
        await pumpEventQueue();
        expect(cancelled, isTrue);
        expect(await mB.pendingAutoResumeContentIds(), isNot(contains(cid)));
      } finally {
        if (!release.isCompleted) release.complete();
        await cancelling;
        await downloading;
        await pumpEventQueue();
        await cancelledSubscription.cancel();
      }
      expect(cancelled, isTrue);
    },
  );

  test(
    'profile shutdown retires a download even while its flush is pending',
    () async {
      final bytes = _rnd(400000, 61);
      const name = 'held-finish.bin';
      final cid = ContentManifest.fromBytes(name, bytes).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      await mA.sendFileStreaming(
        b,
        name,
        bytes.length,
        (o, l) async => Uint8List.sublistView(bytes, o, o + l),
        close: () async {},
      );
      final flushing = Completer<void>();
      final release = Completer<void>();
      final closeStarted = Completer<void>();
      var wrote = 0;
      final downloading = mB.downloadContentToFile(
        a,
        cid,
        '/virtual/held-finish.bin',
        write: (_, piece) async {
          wrote += piece.length;
        },
        flush: () async {
          flushing.complete();
          await release.future;
        },
        close: () async {
          closeStarted.complete();
          await release.future;
        },
      );
      Future<void>? disposal;
      try {
        await flushing.future.timeout(const Duration(seconds: 5));
        expect(wrote, bytes.length);
        disposal = mB.dispose();
        await closeStarted.future.timeout(const Duration(seconds: 2));
        await disposal.timeout(const Duration(seconds: 2));
        expect(release.isCompleted, isFalse);
      } finally {
        if (!release.isCompleted) release.complete();
        await disposal;
        await downloading;
        await pumpEventQueue();
      }
    },
  );

  test('profile closes during a stalled stream piece write', () async {
    final bytes = _rnd(400000, 61);
    const name = 'held-finish.bin';
    final cid = ContentManifest.fromBytes(name, bytes).contentId;
    await mB.setFileDownloadPolicy(
      mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
    );
    await mA.sendFileStreaming(
      b,
      name,
      bytes.length,
      (o, l) async => Uint8List.sublistView(bytes, o, o + l),
      close: () async {},
    );
    final writing = Completer<void>();
    final release = Completer<void>();
    final closeStarted = Completer<void>();
    var wrote = 0;
    final downloading = mB.downloadContentToFile(
      a,
      cid,
      '/virtual/held-finish.bin',
      write: (_, piece) async {
        if (!writing.isCompleted) writing.complete();
        await release.future;
        wrote += piece.length;
      },
      close: () async {
        closeStarted.complete();
        await release.future;
      },
    );
    Future<void>? disposal;
    try {
      await writing.future.timeout(const Duration(seconds: 5));
      expect(wrote, 0);
      disposal = mB.dispose();
      await disposal.timeout(const Duration(seconds: 2));
      expect(closeStarted.isCompleted, isTrue);
      expect(release.isCompleted, isFalse);
    } finally {
      if (!release.isCompleted) release.complete();
      await disposal;
      await downloading;
      await pumpEventQueue();
    }
  });

  test('profile closes during a stalled datagram piece write', () async {
    await mB.dispose();
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
      streamRangeParallelism: 2,
      streamPullMaxAttempts: 1,
      streamRequestTimeout: const Duration(milliseconds: 150),
    )..start();
    tB.openStreamFailures = 100;
    final bytes = _rnd(400000, 61);
    const name = 'held-finish.bin';
    final cid = ContentManifest.fromBytes(name, bytes).contentId;
    await mB.setFileDownloadPolicy(
      mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
    );
    await mA.sendFileStreaming(
      b,
      name,
      bytes.length,
      (o, l) async => Uint8List.sublistView(bytes, o, o + l),
      close: () async {},
    );
    final writing = Completer<void>();
    final release = Completer<void>();
    final closeStarted = Completer<void>();
    var wrote = 0;
    final downloading = mB.downloadContentToFile(
      a,
      cid,
      '/virtual/held-finish.bin',
      write: (_, piece) async {
        if (!writing.isCompleted) writing.complete();
        await release.future;
        wrote += piece.length;
      },
      close: () async {
        closeStarted.complete();
        await release.future;
      },
    );
    Future<void>? disposal;
    try {
      await writing.future.timeout(const Duration(seconds: 9));
      expect(wrote, 0);
      disposal = mB.dispose();
      await disposal.timeout(const Duration(seconds: 2));
      expect(tB.openedStreamCount, 0);
      expect(release.isCompleted, isFalse);
    } finally {
      if (!release.isCompleted) release.complete();
      await disposal;
      await downloading;
      await pumpEventQueue();
    }
  });

  test('a stalled direct policy still allows the anonymous route', () async {
    await mB.dispose();
    final entered = Completer<void>();
    final allow = Completer<bool>();
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
      streamRequestTimeout: const Duration(milliseconds: 150),
      p2pStreamAllowed: (peer) {
        if (!entered.isCompleted) entered.complete();
        return allow.future;
      },
    )..start();
    final bytes = _rnd(400000, 61);
    final cid = await advertiseFromA(bytes, name: 'route-check.bin');
    final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
    received.ignore();
    final downloading = mB.downloadContentToFile(
      a,
      cid,
      '/virtual/route-check.bin',
      write: (_, _) async {},
      close: () async {},
    );
    try {
      await entered.future.timeout(const Duration(seconds: 5));
      expect(await downloading, ContentDownloadResult.started);
      await received.timeout(const Duration(seconds: 5));
      expect(allow.isCompleted, isFalse);
      expect(tB.openedStreamCount, greaterThan(0));
    } finally {
      if (!allow.isCompleted) allow.complete(false);
      await downloading;
    }
  });

  test(
    'a stalled destination read expires without publishing a saved file',
    () async {
      await mB.dispose();
      mB = MessagingService(
        tB,
        sB,
        plainFileStream: true,
        destinationIoTimeout: const Duration(milliseconds: 350),
        contentPacing: Duration.zero,
      )..start();
      final cid = await advertiseFromA(
        _rnd(400000, 61),
        name: 'resume-read.bin',
      );
      final entered = Completer<void>();
      final release = Completer<Uint8List>();
      final failure = mB.contentDownloadFailed.firstWhere((id) => id == cid);
      failure.ignore();
      final downloading = mB.downloadContentToFileFromAny(
        [a],
        cid,
        '/virtual/resume-read.bin',
        read: (offset, length) {
          if (!entered.isCompleted) entered.complete();
          return release.future;
        },
        write: (_, _) async =>
            fail('a stalled destination must not be written'),
        close: () async {},
      );
      try {
        await entered.future.timeout(const Duration(seconds: 4));
        await failure.timeout(const Duration(seconds: 3));
        expect(release.isCompleted, isFalse);
        expect(await mB.contentSavedPath(cid), isNull);
      } finally {
        release.complete(Uint8List(0));
        await downloading;
      }
    },
  );

  test(
    'a paused notification subscriber cannot hold profile shutdown',
    () async {
      final subscriber = mB.changes.listen((_) {});
      subscriber.pause();
      final cleanup = mB.dispose();
      try {
        await cleanup.timeout(const Duration(seconds: 1));
      } finally {
        await subscriber.cancel();
        await cleanup;
      }
    },
  );

  test('PLAIN-FILE download resumes byte-level: pieces already on disk are '
      'hash-verified via the sink reader and NOT re-fetched', () async {
    final data = _rnd(700000, 61); // 3 pieces at the default 256 KiB.
    final manifest = ContentManifest.fromBytes('plain-resume.bin', data);
    final cid = manifest.contentId;

    await mB.setFileDownloadPolicy(
      mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
    );
    final serveOffsets = <int>[];
    await mA.sendFileStreaming(b, 'plain-resume.bin', data.length, (
      o,
      l,
    ) async {
      serveOffsets.add(o);
      return Uint8List.sublistView(data, o, o + l);
    }, close: () async {});
    serveOffsets.clear(); // ignore manifest hashing reads.
    await Future<void>.delayed(const Duration(milliseconds: 80));

    // A plain-file destination that ALREADY holds pieces 0 and 1 (a prior run
    // wrote them before a restart). The sink exposes read() — the resume path.
    final onDisk = <int, Uint8List>{};
    void seed(int i) => onDisk[i * manifest.pieceSize] = Uint8List.sublistView(
      data,
      i * manifest.pieceSize,
      i * manifest.pieceSize + manifest.pieceLength(i),
    );
    seed(0);
    seed(1);

    final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
    final r = await mB.downloadContentToFileFromAny(
      [a],
      cid,
      '/virtual/plain-resume.bin',
      write: (offset, bytes) async => onDisk[offset] = bytes,
      read: (offset, length) async {
        final b = onDisk[offset];
        if (b == null || b.length != length) return null;
        return b;
      },
      close: () async {},
    );
    expect(r, ContentDownloadResult.started);
    await got.timeout(const Duration(seconds: 20));

    // The whole file is now assembled at the destination…
    final assembled = BytesBuilder();
    for (var i = 0; i < manifest.pieceCount; i++) {
      assembled.add(onDisk[i * manifest.pieceSize]!);
    }
    expect(assembled.toBytes(), data);
    // …but pieces 0 and 1 were already on disk, so only piece 2's offset was
    // fetched from the holder.
    expect(serveOffsets, isNot(contains(0)));
    expect(serveOffsets, isNot(contains(manifest.pieceSize)));
    expect(
      serveOffsets,
      contains(2 * manifest.pieceSize),
      reason: 'only the missing piece is re-fetched on resume',
    );
  });

  test('single-holder plaintext resume probes a missing manifest before '
      'requesting only missing bytes', () async {
    final data = _rnd(700000, 62);
    final manifest = ContentManifest.fromBytes(
      'resume-without-offer.bin',
      data,
    );
    final cid = manifest.contentId;
    final serveReads = <({int offset, int length})>[];
    tA.peer = null; // No manifest or manifest reference reaches the receiver.
    await mA.sendFileStreaming(b, manifest.name, data.length, (o, l) async {
      serveReads.add((offset: o, length: l));
      return Uint8List.sublistView(data, o, o + l);
    }, close: () async {});
    serveReads.clear();
    tA.peer = tB;
    expect(await sB.loadFile('mf:$cid'), isNull);

    final dir = await Directory.systemTemp.createTemp('xveil-resume-no-offer-');
    addTearDown(() => dir.delete(recursive: true));
    final destination = File('${dir.path}/resume.bin');
    final prefix = 2 * manifest.pieceSize;
    await destination.writeAsBytes(Uint8List.sublistView(data, 0, prefix));
    final sink = (await veilPlainFileSinkOpener(
      destination.path,
      resume: true,
      expectedIdentity: plainDownloadDestinationIdentity(destination.path),
    ))!;
    addTearDown(sink.close);
    final written = <int>[];
    final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
    got.ignore();
    expect(
      await mB.downloadContentToFileFromAny(
        [a],
        cid,
        destination.path,
        write: (offset, bytes) async {
          written.add(offset);
          await sink.write(offset, bytes);
        },
        read: sink.read,
        close: sink.close,
      ),
      ContentDownloadResult.started,
    );
    expect(
      (await got.timeout(const Duration(seconds: 10))).savedToPath,
      destination.path,
    );
    expect(await destination.readAsBytes(), data);
    expect(written, [prefix]);
    expect(serveReads.any((read) => read.offset >= prefix), isTrue);
    expect(
      serveReads.where((read) => read.offset < prefix),
      everyElement((offset: 0, length: 1)),
      reason: 'only a manifest probe may touch the verified prefix',
    );
  });

  test('STREAM range pull survives a transient stream-open outage', () async {
    await mB.dispose();
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
      // Explicit fanout keeps the single-source pull on the range-swarm path.
      streamRangeParallelism: 3,
      streamRangeTargetBytes: ContentManifest.defaultPieceSize,
    )..start();
    final data = _rnd(700000, 53); // 3 pieces at the default 256 KiB.
    final cid = ContentManifest.fromBytes('range-outage.bin', data).contentId;
    await mB.setFileDownloadPolicy(
      mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
    );
    await mA.sendFileStreaming(
      b,
      'range-outage.bin',
      data.length,
      (o, l) async => Uint8List.sublistView(data, o, o + l),
      close: () async {},
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));

    // Three workers × three failed open waves. The old range-pull budget
    // (3 attempts/piece for one source) gave up here; a Wi-Fi→mobile handoff can
    // easily look like this before fresh circuits/streams become available.
    tB.openStreamFailures = 9;

    final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
    expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
    await got.timeout(const Duration(seconds: 20));

    expect(await sB.loadFile(cid), data);
    expect(
      tB.openStreamAttemptCount,
      greaterThanOrEqualTo(12),
      reason:
          'range workers should keep retrying after the first three failed waves',
    );
  });

  test(
    'STREAM range pull opens enough parallel piece streams for large files',
    () async {
      await mA.dispose();
      await mB.dispose();
      mA = MessagingService(
        tA,
        sA,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamRangeParallelism: 6,
        streamRangeTargetBytes: ContentManifest.defaultPieceSize,
      )..start();
      mB = MessagingService(
        tB,
        sB,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamRangeParallelism: 6,
        streamRangeTargetBytes: ContentManifest.defaultPieceSize,
      )..start();

      final size = ContentManifest.defaultPieceSize * 6 + 1;
      final data = _rnd(size, 71);
      final cid = ContentManifest.fromBytes('parallel.bin', data).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      await mA.sendFileStreaming(
        b,
        'parallel.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      await got.timeout(const Duration(seconds: 20));
      expect(await sB.loadFile(cid), data);
      expect(
        tB.openedStreamCount,
        greaterThanOrEqualTo(6),
        reason:
            'large range downloads should fan out beyond the old 3-stream cap',
      );
    },
  );

  test(
    'STREAM swarm: a downloaded blob can be served to another accepted peer',
    () async {
      final data = _rnd(520000, 17); // multi-piece
      final cid = ContentManifest.fromBytes('swarm.bin', data).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );

      // A offers and serves from its original source; B downloads into its app
      // storage. This is the "first leecher completes" phase.
      await mA.sendFileStreaming(
        b,
        'swarm.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final gotB = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      await gotB.timeout(const Duration(seconds: 20));
      expect(await sB.loadFile(cid), data);

      // Now C has only B as its source. B no longer has A's original file handle;
      // it must seed the verified stored blob via readFileRange.
      final c = _id(3);
      final tC = _StreamLink(c);
      final sC = HiddenVolumeStorage(_mem());
      await sC.open(password: 'c', createIfMissing: true);
      final mC = MessagingService(
        tC,
        sC,
        contentPacing: Duration.zero,
        plainFileStream: true,
      )..start();
      addTearDown(() async {
        await mC.dispose();
        await sC.close();
      });
      await sB.upsertContact(
        Contact(nodeId: c, status: ContactStatus.accepted),
      );
      await sC.upsertContact(
        Contact(nodeId: b, status: ContactStatus.accepted),
      );
      tB.peer = tC;
      tC.peer = tB;

      final gotC = mC.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(await mC.downloadContent(b, cid), ContentDownloadResult.started);
      final ev = await gotC.timeout(const Duration(seconds: 20));
      expect(ev.contentId, cid);
      expect(await sC.loadFile(cid), data);

      // Registering the same bytes in a group narrows future swarm access.
      expect(await mB.registerGroupContent(data, name: 'swarm.bin'), cid);
      final probe = (await tC.openStream(b))!;
      try {
        await probe.write(Uint8List(48)..setAll(0, NodeId.fromHex(cid).bytes));
        expect(await probe.read().timeout(const Duration(seconds: 3)), isEmpty);
      } finally {
        await probe.close();
      }
    },
  );

  test(
    'linked browser can interrupt a pending stream probe only for its own file',
    () async {
      final device = _id(61);
      final other = _id(62);
      final data = _rnd(100, 25);
      final manifest = ContentManifest.fromBytes('linked.bin', data);
      final cid = manifest.contentId;
      mB.isOwnDevice = (p) async => p == b || p == device || p == other;
      final opening = Completer<void>();
      final release = Completer<void>();
      tB.beforeP2POpen = () {
        if (!opening.isCompleted) opening.complete();
        return release.future;
      };
      addTearDown(() => release.complete());
      final hint = groupContentManifestEnvelope(
        jsonEncode({...manifest.toJson(), 'datagramsOnly': true}),
      );
      Future<void> receive(
        WireEnvelope env,
        NodeId source, [
        SenderProvenance provenance = SenderProvenance.signed,
      ]) => mB.deliverInbound(
        InboundMessage(
          src: b,
          srcDevice: source,
          payload: env.encode(),
          provenance: provenance,
        ),
      );
      await receive(hint, device);
      expect(mB.offeredContentCount, 0);
      final pull = mB.downloadGroupContentFromAny([device], cid);
      await opening.future.timeout(const Duration(seconds: 2));
      await receive(hint, device, SenderProvenance.claimed);
      await receive(hint, other);
      expect(mB.offeredContentCount, 0);
      await receive(hint, device);
      expect(
        await pull.timeout(const Duration(seconds: 1)),
        ContentDownloadResult.started,
      );
      final chunk = pieceChunkEnvelope(
        contentId: cid,
        pieceIndex: 0,
        chunkIndex: 0,
        chunkCount: 1,
        data: data,
      );
      await receive(chunk, other);
      await receive(chunk, device, SenderProvenance.claimed);
      expect(await sB.hasFile(cid), isFalse);
      await receive(chunk, device);
      expect(await sB.loadFile(cid), data);
      expect(await sB.loadMessages(device.hex), isEmpty);
    },
  );

  for (final offset in clockStandOffsets) {
    for (final public in [false, true]) {
      test(
        'GROUP/PUBLIC content lease ($public) uses elapsed time at ${offset}s',
        () async {
          final base = DateTime.now();
          var wall = base;
          var elapsed = base;
          await mA.dispose();
          await mB.dispose();
          mA = MessagingService(
            tA,
            sA,
            now: () => wall,
            retryNow: () => elapsed,
            contentPacing: Duration.zero,
            plainFileStream: true,
          )..start();
          mB = MessagingService(
            tB,
            sB,
            now: () => wall,
            retryNow: () => elapsed,
            contentPacing: Duration.zero,
            plainFileStream: true,
          )..start();
          final data = _rnd(18000, 37);
          final cid = await mA.registerGroupContent(data, name: 'clock.bin');
          final ttl = public
              ? kSpacePublicMediaGrantRequestWindow
              : const Duration(minutes: 10);
          final hint = Completer<Uint8List>();
          final release = Completer<void>();
          addTearDown(() {
            if (!release.isCompleted) release.complete();
          });
          tA.beforeSend = (payload) async {
            if (WireEnvelope.decode(payload).kind ==
                    WireKind.groupContentManifest &&
                !hint.isCompleted) {
              hint.complete(payload);
              await release.future;
            }
          };
          if (public) {
            mA.onSpacePublicMediaGrantRequest = (peer, _) async {
              mA.grantGroupContentServe(peer, cid, ttl: ttl);
            };
            final request = SpacePublicMediaGrantRequest(
              spaceId: _id(9),
              descriptorHash: '11' * 32,
              manifestHash: '22' * 32,
              contentId: cid,
              requester: b,
              requesterPublicKey: b.bytes,
              nonce: '33' * 32,
              createdAtMs: wall.millisecondsSinceEpoch,
              signature: Uint8List(64),
            );
            await mB.sendSpacePublicMediaGrantRequest(
              a,
              jsonEncode(request.toJson()),
            );
          } else {
            mA.onGroupContentRequest = (peer, _) {
              mA.grantGroupContentServe(peer, cid, ttl: ttl);
            };
            final request = GroupContentRequest(
              groupId: _id(9),
              contentId: cid,
              requester: b,
              nonce: 'clock',
              tsMs: wall.millisecondsSinceEpoch,
              signature: Uint8List(0),
            );
            await mB.sendGroupContentRequest(a, jsonEncode(request.toJson()));
          }
          final payload = await hint.future.timeout(const Duration(seconds: 2));
          expect(
            mA.debugGroupServeGrants().single['expiresInMs'],
            ttl.inMilliseconds,
          );

          elapsed = base.add(ttl - const Duration(milliseconds: 1));
          wall = elapsed.add(Duration(seconds: offset));
          expect(mA.debugGroupServeGrants().single['expiresInMs'], 1);
          tB.warmedPeers.clear();
          release.complete();
          for (var i = 0; i < 100 && tB.warmedPeers.isEmpty; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          expect(tB.warmedPeers, contains(a.hex));

          // The inverse wall correction cannot renew an expired local lease.
          elapsed = base.add(ttl);
          wall = elapsed.subtract(Duration(seconds: offset));
          expect(mA.debugGroupServeGrants(), isEmpty);
          tB.warmedPeers.clear();
          await tA.send(b, payload);
          await Future<void>.delayed(const Duration(milliseconds: 30));
          expect(tB.warmedPeers, isEmpty);
        },
      );
    }
  }

  for (final scenario in [
    'datagrams',
    'lost probe',
    'withdrawn after probe',
    'oversized tail',
    'unaccepted',
  ]) {
    test('a single group holder resumes a broken stream ($scenario)', () async {
      final lostProbe = scenario == 'lost probe';
      final withdrawn = scenario == 'withdrawn after probe';
      final fallback = scenario == 'datagrams' || lostProbe;
      if (lostProbe || withdrawn) {
        var dropped = false;
        tA.beforeSend = (payload) async {
          if (WireEnvelope.decode(payload).kind != WireKind.pieceChunk) return;
          tA.dropPieceChunks = !dropped;
          dropped = true;
          if (withdrawn) {
            await sB.upsertContact(
              Contact(nodeId: a, status: ContactStatus.pendingIncoming),
            );
          }
        };
      }
      if (scenario == 'unaccepted') {
        await sB.upsertContact(
          Contact(nodeId: a, status: ContactStatus.pendingIncoming),
        );
      }
      const piece = ContentManifest.defaultPieceSize;
      final bytes = _rnd(
        (scenario == 'oversized tail' ? 16 : 3) * piece + 17,
        77,
      );
      final cid = await mA.registerGroupContentStreaming(
        'relay.bin',
        bytes.length,
        (offset, length) async =>
            Uint8List.sublistView(bytes, offset, offset + length),
        close: () async {},
      );
      mA.grantGroupContentServe(b, cid);
      // Manifest probe, interrupted payload and then a stalled reconnect.
      tA.acceptStreamWrappers.add((stream) => stream);
      tA.acceptStreamWrappers.add(
        (stream) => _BlackholeWriteStream(
          stream,
          passBytes: piece + 8192,
          closeOnCut: true,
        ),
      );
      tB.openStreamWrappers.addAll([
        (stream) => stream,
        (stream) => stream,
        (stream) => _ConnectionGateStream(
          stream,
          fallback ? null : Duration(seconds: withdrawn ? 7 : 3),
        ),
      ]);
      final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(
        await mB
            .downloadGroupContentFromAny([a], cid)
            .timeout(const Duration(seconds: 9)),
        ContentDownloadResult.started,
      );
      await received.timeout(const Duration(seconds: 5));
      final requests = tB.sentPayloads
          .map(WireEnvelope.decode)
          .where((frame) => frame.kind == WireKind.pieceRequest)
          .map((frame) => parsePieceRequest(frame.body))
          .toList();
      if (fallback) {
        expect(requests.first.indices, [3]);
        if (lostProbe) expect(requests[1].indices, [3]);
        expect(requests.expand((r) => r.indices ?? r.bitmaps!.keys).toSet(), {
          1,
          2,
          3,
        });
      } else if (withdrawn) {
        expect(requests.single.indices, [3]);
      } else {
        expect(requests, isEmpty);
      }
      expect(await sB.loadFile(cid), bytes);
      expect(await sB.loadMessages(a.hex), isEmpty);
    });
  }

  test('a group pull changes holder at the last verified piece', () async {
    final c = _id(3);
    final tC = _StreamLink(c);
    final sC = HiddenVolumeStorage(_mem());
    await sC.open(password: 'c', createIfMissing: true);
    final mC = MessagingService(tC, sC, contentPacing: Duration.zero)..start();
    addTearDown(() async {
      await mC.dispose();
      await sC.close();
    });
    tC.routes[a.hex] = tA;
    tC.routes[b.hex] = tB;
    tA.routes[c.hex] = tC;
    tB.routes[c.hex] = tC;
    const name = 'handoff.bin';
    final bytes = _rnd(900000, 61);
    final piece = MessagingService.adaptivePieceSize(bytes.length);
    final reads = <int>[];
    Future<String> register(MessagingService source) =>
        source.registerGroupContentStreaming(name, bytes.length, (
          offset,
          length,
        ) async {
          if (source == mB && length > 1) reads.add(offset);
          return Uint8List.sublistView(bytes, offset, offset + length);
        }, close: () async {});
    final cid = await register(mA);
    expect(await register(mB), cid);
    reads.clear();
    mA.grantGroupContentServe(c, cid);
    // Let the header probe finish. Interrupt the payload mid-second piece.
    tA.acceptStreamWrappers.add((stream) => stream);
    tA.acceptStreamWrappers.add(
      (stream) => _BlackholeWriteStream(
        stream,
        passBytes: piece + 8192,
        closeOnCut: true,
        onCut: () {
          tC.routes.remove(a.hex);
          mB.grantGroupContentServe(c, cid);
        },
      ),
    );
    final sources = Completer<Set<NodeId>>();
    mC.onGroupContentVerifiedSources = (_, peers) async =>
        sources.complete(peers);
    expect(
      await mC
          .downloadGroupContentFromAny([a, b], cid)
          .timeout(const Duration(seconds: 8)),
      ContentDownloadResult.started,
    );
    expect(await sources.future.timeout(const Duration(seconds: 2)), {a, b});
    expect(reads.first, piece);
    expect(reads, isNot(contains(0)));
    expect(await sC.loadFile(cid), bytes);
    expect(await sC.loadMessages(a.hex), isEmpty);
    expect(await sC.loadMessages(b.hex), isEmpty);
  });

  for (final lateHint in [true, false]) {
    test('a partial group file skips verified pieces after a '
        '${lateHint ? "late offer" : "manifest probe"}', () async {
      const name = 'interrupted.bin';
      final bytes = _rnd(700000, 59);
      final manifest = ContentManifest.fromBytes(name, bytes);
      final reads = <(int, int)>[];
      final cid = await mA.registerGroupContentStreaming(
        name,
        bytes.length,
        (offset, length) async {
          reads.add((offset, length));
          return Uint8List.sublistView(bytes, offset, offset + length);
        },
        close: () async {},
      );
      expect(cid, manifest.contentId);
      reads.clear();
      await sB.storeFilePiece(
        cid,
        0,
        manifest.pieceCount,
        manifest.pieceSize,
        bytes.length,
        Uint8List.sublistView(bytes, 0, manifest.pieceSize),
        name: name,
      );
      final probing = Completer<void>();
      var closed = false;
      if (lateHint) {
        // Only a stored blob can trigger the live holder announcement.
        await sA.storeFile(cid, bytes, name: name);
        tB.openStreamWrappers.add(
          (stream) => _OnCloseStream(
            _BlackholeWriteStream(
              stream,
              passBytes: 0,
              onCut: () => probing.complete(),
            ),
            onClose: () => closed = true,
          ),
        );
      } else {
        // A live streaming source without a stored copy serves the probe.
        mA.grantGroupContentServe(b, cid);
      }
      final download = mB.downloadGroupContentFromAny([a], cid);
      if (lateHint) {
        await probing.future.timeout(const Duration(seconds: 3));
        mA.grantGroupContentServe(b, cid);
      }
      expect(
        await download.timeout(const Duration(seconds: 5)),
        ContentDownloadResult.started,
      );
      if (lateHint) expect(closed, isTrue);
      expect(await sB.loadFile(cid), bytes);
      expect(await sB.loadMessages(a.hex), isEmpty);
      expect(reads.where((r) => r.$1 == 0 && r.$2 > 1), isEmpty);
      expect(reads.any((r) => r.$1 == manifest.pieceSize), isTrue);
    });
  }

  test(
    'GROUP holder hint stays out of an accepted contact chat and warms pull',
    () async {
      final data = _rnd(180000, 37);
      final cid = await mA.registerGroupContent(
        data,
        name: 'accepted-group.bin',
      );
      final grantObserved = Completer<void>();
      mA.onGroupContentRequest = (peer, _) {
        mA.grantGroupContentServe(peer, cid);
        if (!grantObserved.isCompleted) grantObserved.complete();
      };
      final request = GroupContentRequest(
        groupId: _id(9),
        contentId: cid,
        requester: b,
        nonce: 'accepted-contact',
        tsMs: DateTime.now().millisecondsSinceEpoch,
        signature: Uint8List(0),
      );

      await mB.sendGroupContentRequest(a, jsonEncode(request.toJson()));
      await grantObserved.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 100));

      final holderFrames = tA.sentPayloads
          .map(WireEnvelope.decode)
          .where((env) => env.kind == WireKind.groupContentManifest)
          .toList();
      expect(holderFrames, hasLength(1));
      expect(
        await sB.loadMessages(a.hex),
        isEmpty,
        reason: 'a Space holder hint is not a direct-chat file offer',
      );
      expect(
        tB.sentPayloads.map(WireEnvelope.decode).map((env) => env.kind),
        isNot(contains(anyOf(WireKind.ack, WireKind.pieceRequest))),
        reason: 'the live hint cannot auto-download or emit a read oracle',
      );
      expect(await sB.hasFile(cid), isFalse);
      expect(tB.warmedPeers, contains(a.hex));

      final chunksBefore = tA.sentPayloads
          .map(WireEnvelope.decode)
          .where((env) => env.kind == WireKind.pieceChunk)
          .length;
      await tB.send(
        a,
        pieceRequestEnvelope(contentId: cid, indices: [0]).encode(),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(
        tA.sentPayloads
            .map(WireEnvelope.decode)
            .where((env) => env.kind == WireKind.pieceChunk)
            .length,
        greaterThan(chunksBefore),
        reason: 'a registered group blob must retain datagram fallback serving',
      );

      final gotB = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(
        await mB.downloadGroupContentFromAny([a], cid),
        ContentDownloadResult.started,
      );
      final event = await gotB.timeout(const Duration(seconds: 20));
      expect(event.contentId, cid);
      expect(await sB.loadFile(cid), data);
      expect(
        await sB.loadMessages(a.hex),
        isEmpty,
        reason: 'completing a Space pull must not create a direct-chat row',
      );
      expect(
        tB.sentPayloads.map(WireEnvelope.decode).map((env) => env.kind),
        isNot(contains(WireKind.ack)),
        reason: 'a Space completion uses its scoped receipt, not a 1:1 ACK',
      );
      expect(tB.openStreamAttemptsByPeer[a.hex], greaterThan(0));
      expect(
        tB.openStreamAttemptCount,
        tB.openedStreamCount,
        reason: 'the warmed in-memory route must not lose an open attempt',
      );
    },
  );

  test(
    'PUBLIC media grant streams and re-seeds verified bytes without group receipts',
    () async {
      final data = _rnd(240000, 83);
      final cid = await mA.registerGroupContent(data, name: 'public-media.bin');
      final c = _id(3);
      final tC = _StreamLink(c);
      final sC = HiddenVolumeStorage(_mem());
      await sC.open(password: 'c', createIfMissing: true);
      final mC = MessagingService(
        tC,
        sC,
        contentPacing: Duration.zero,
        plainFileStream: true,
      )..start();
      addTearDown(() async {
        await mC.dispose();
        await sC.close();
      });
      tC.routes[a.hex] = tA;
      tA.routes[c.hex] = tC;

      final granted = Completer<void>();
      mA.onSpacePublicMediaGrantRequest = (peer, _) async {
        mA.grantGroupContentServe(
          peer,
          cid,
          ttl: kSpacePublicMediaGrantRequestWindow,
        );
        if (!granted.isCompleted) granted.complete();
      };
      final request = SpacePublicMediaGrantRequest(
        spaceId: _id(9),
        descriptorHash: '11' * 32,
        manifestHash: '22' * 32,
        contentId: cid,
        requester: c,
        requesterPublicKey: c.bytes,
        nonce: '33' * 32,
        createdAtMs: DateTime.now().millisecondsSinceEpoch,
        signature: Uint8List(64),
      );
      await mC.sendSpacePublicMediaGrantRequest(
        a,
        jsonEncode(request.toJson()),
      );
      await granted.future.timeout(const Duration(seconds: 2));
      final liveGrant = mA.debugGroupServeGrants().single;
      expect(liveGrant['peer'], c.hex);
      expect(liveGrant['cid'], cid);
      expect(
        liveGrant['expiresInMs'] as int,
        lessThanOrEqualTo(kSpacePublicMediaGrantRequestWindow.inMilliseconds),
      );

      final got = mC.contentReceived.firstWhere((e) => e.contentId == cid);
      var membershipReceipts = 0;
      mC.onGroupContentVerifiedSources = (_, _) async {
        membershipReceipts++;
      };
      expect(
        await mC.downloadPublicSpaceContentFromAny([a], cid),
        ContentDownloadResult.started,
      );
      final event = await got.timeout(const Duration(seconds: 20));
      expect(event.contentId, cid);
      expect(await sC.loadFile(cid), data);
      expect(await sA.getContact(c), isNull);
      expect(await sC.getContact(a), isNull);
      expect(await sA.loadMessages(c.hex), isEmpty);
      expect(await sC.loadMessages(a.hex), isEmpty);
      expect(
        tC.sentPayloads.map(WireEnvelope.decode).map((env) => env.kind),
        isNot(contains(WireKind.ack)),
      );
      expect(
        membershipReceipts,
        0,
        reason: 'a public capability pull must not mint membership evidence',
      );

      // C is now a durable secondary holder. With A absent from this phase, D
      // can fetch the same verified blob through an independently authorized
      // public grant without creating either a contact or group receipt.
      final d = _id(4);
      final tD = _StreamLink(d);
      final sD = HiddenVolumeStorage(_mem());
      await sD.open(password: 'd', createIfMissing: true);
      final mD = MessagingService(
        tD,
        sD,
        contentPacing: Duration.zero,
        plainFileStream: true,
      )..start();
      addTearDown(() async {
        await mD.dispose();
        await sD.close();
      });
      tD.routes[c.hex] = tC;
      tC.routes[d.hex] = tD;
      final secondaryGranted = Completer<void>();
      mC.onSpacePublicMediaGrantRequest = (peer, _) async {
        mC.grantGroupContentServe(
          peer,
          cid,
          ttl: kSpacePublicMediaGrantRequestWindow,
        );
        if (!secondaryGranted.isCompleted) secondaryGranted.complete();
      };
      final secondaryRequest = SpacePublicMediaGrantRequest(
        spaceId: _id(9),
        descriptorHash: '11' * 32,
        manifestHash: '22' * 32,
        contentId: cid,
        requester: d,
        requesterPublicKey: d.bytes,
        nonce: '44' * 32,
        createdAtMs: DateTime.now().millisecondsSinceEpoch,
        signature: Uint8List(64),
      );
      await mD.sendSpacePublicMediaGrantRequest(
        c,
        jsonEncode(secondaryRequest.toJson()),
      );
      await secondaryGranted.future.timeout(const Duration(seconds: 2));
      final gotD = mD.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(
        await mD.downloadPublicSpaceContentFromAny([c], cid),
        ContentDownloadResult.started,
      );
      await gotD.timeout(const Duration(seconds: 20));
      expect(await sD.loadFile(cid), data);
      expect(await sD.getContact(c), isNull);
    },
  );

  test(
    'GROUP swarm: a non-contact member re-seeds after the author goes offline',
    () async {
      final data = _rnd(530000, 19);
      final cid = ContentManifest.fromBytes('group-reseed.bin', data).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );

      // Author A seeds member B. B keeps only the verified encrypted blob and
      // manifest; the original source is deliberately absent from phase two.
      await mA.sendFileStreaming(
        b,
        'group-reseed.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final gotB = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      await gotB.timeout(const Duration(seconds: 20));
      expect(await sB.loadFile(cid), data);

      final c = _id(3);
      final tC = _StreamLink(c);
      final sC = HiddenVolumeStorage(_mem());
      await sC.open(password: 'c', createIfMissing: true);
      final mC = MessagingService(
        tC,
        sC,
        contentPacing: Duration.zero,
        plainFileStream: true,
      )..start();
      addTearDown(() async {
        await mC.dispose();
        await sC.close();
      });

      // No B<->C contact exists. Model the wire tail after GroupService has
      // validated C's signed membership request: sending the request scopes the
      // receiver before B's grant announces that it really holds the blob.
      tC.peer = null; // A is offline; only the explicit B route is viable.
      // A native route discovery can occupy an initial open for tens of
      // seconds. The live holder announcement must select B without opening A.
      tC.openStreamDelays[a.hex] = const Duration(seconds: 2);
      tC.routes[b.hex] = tB;
      tB.routes[c.hex] = tC;
      final grantObserved = Completer<void>();
      mB.onGroupContentRequest = (peer, _) {
        mB.grantGroupContentServe(peer, cid);
        if (!grantObserved.isCompleted) grantObserved.complete();
      };
      final request = GroupContentRequest(
        groupId: _id(9),
        contentId: cid,
        requester: c,
        nonce: '01',
        tsMs: DateTime.now().millisecondsSinceEpoch,
        signature: Uint8List(0),
      );
      await mC.sendGroupContentRequest(b, jsonEncode(request.toJson()));
      await grantObserved.future.timeout(const Duration(seconds: 2));
      final holderAdvertised = Completer<void>();
      Timer.periodic(const Duration(milliseconds: 10), (timer) {
        final sent = tB.sentPayloads.any((payload) {
          try {
            return WireEnvelope.decode(payload).kind ==
                WireKind.groupContentManifest;
          } catch (_) {
            return false;
          }
        });
        if (!sent) return;
        timer.cancel();
        if (!holderAdvertised.isCompleted) holderAdvertised.complete();
      });
      await holderAdvertised.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 100));

      final verifiedSources = Completer<Set<NodeId>>();
      mC.onGroupContentVerifiedSources = (contentId, sources) async {
        expect(contentId, cid);
        if (!verifiedSources.isCompleted) {
          verifiedSources.complete(sources);
        }
      };
      final gotC = mC.contentReceived.firstWhere((e) => e.contentId == cid);
      final sw = Stopwatch()..start();
      expect(
        await mC.downloadGroupContentFromAny([a, b], cid),
        ContentDownloadResult.started,
      );
      expect(
        tC.openStreamAttemptsByPeer[a.hex] ?? 0,
        0,
        reason: 'the holder hint must bypass the offline author entirely',
      );
      expect(
        sw.elapsed,
        lessThan(const Duration(milliseconds: 1500)),
        reason: 'the live member must win without waiting for offline A',
      );
      final event = await gotC.timeout(const Duration(seconds: 20));
      expect(event.contentId, cid);
      expect(await sC.loadFile(cid), data);
      expect(
        await verifiedSources.future.timeout(const Duration(seconds: 2)),
        {b},
        reason:
            'only the actual verified byte source, never offline candidates, '
            'may become receipt/proof material',
      );
      expect(await sC.getContact(b), isNull, reason: 'no 1:1 gate was created');

      final receiptSeen = Completer<(NodeId, String)>();
      mB.onGroupContentReceipt = (peer, body) {
        if (!receiptSeen.isCompleted) receiptSeen.complete((peer, body));
      };
      final pendingBefore = [
        for (final frame in await sC.pendingOutboxFrames()) frame.frameId,
      ];
      final repliesBefore = tB.sentPayloads.length;
      const receiptJson = '{"gid":"09","cid":"verified","n":"01"}';
      await mC.sendGroupContentReceipt(b, receiptJson);
      expect(await receiptSeen.future.timeout(const Duration(seconds: 2)), (
        c,
        receiptJson,
      ));
      expect(
        [for (final frame in await sC.pendingOutboxFrames()) frame.frameId],
        pendingBefore,
        reason: 'completion receipts are never persisted into the outbox',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        tB.sentPayloads,
        hasLength(repliesBefore),
        reason: 'the holder must not ACK a completion receipt',
      );
    },
  );

  test(
    'STREAM swarm download falls through to the next accepted source',
    () async {
      final data = _rnd(540000, 23);
      final cid = ContentManifest.fromBytes('multi-source.bin', data).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );

      // A seeds B first; B becomes a verified holder.
      await mA.sendFileStreaming(
        b,
        'multi-source.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final gotB = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      await gotB.timeout(const Duration(seconds: 20));
      expect(await sB.loadFile(cid), data);

      final c = _id(3);
      final d = _id(4);
      final e = _id(5);
      final tC = _StreamLink(c);
      final tD = _StreamLink(d);
      final tE = _StreamLink(e);
      final sC = HiddenVolumeStorage(_mem());
      final sD = HiddenVolumeStorage(_mem());
      final sE = HiddenVolumeStorage(_mem());
      await sC.open(password: 'c', createIfMissing: true);
      await sD.open(password: 'd', createIfMissing: true);
      await sE.open(password: 'e', createIfMissing: true);
      final mC = MessagingService(
        tC,
        sC,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamPullMaxAttempts: 2,
      )..start();
      final mD = MessagingService(
        tD,
        sD,
        contentPacing: Duration.zero,
        plainFileStream: true,
      )..start();
      final mE = MessagingService(
        tE,
        sE,
        contentPacing: Duration.zero,
        plainFileStream: true,
      )..start();
      addTearDown(() async {
        await mC.dispose();
        await mD.dispose();
        await mE.dispose();
        await sC.close();
        await sD.close();
        await sE.close();
      });

      await sC.upsertContact(
        Contact(nodeId: d, status: ContactStatus.accepted),
      );
      await sD.upsertContact(
        Contact(nodeId: c, status: ContactStatus.accepted),
      );
      await sC.upsertContact(
        Contact(nodeId: e, status: ContactStatus.accepted),
      );
      await sE.upsertContact(
        Contact(nodeId: c, status: ContactStatus.accepted),
      );
      await sC.upsertContact(
        Contact(nodeId: b, status: ContactStatus.accepted),
      );
      await sB.upsertContact(
        Contact(nodeId: c, status: ContactStatus.accepted),
      );
      await mC.setFileDownloadPolicy(
        mC.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      tC.routes[d.hex] = tD;
      tC.routes[e.hex] = tE;
      tC.routes[b.hex] = tB;
      tB.routes[c.hex] = tC;
      tD.routes[c.hex] = tC;
      tE.routes[c.hex] = tC;

      await mD.sendFileStreaming(
        c,
        'multi-source.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      await mE.sendFileStreaming(
        c,
        'multi-source.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      await mB.sendFileStreaming(c, 'multi-source.bin', data.length, (
        o,
        l,
      ) async {
        final bytes = await sB.readFileRange(cid, o, l);
        if (bytes == null) throw StateError('stored blob missing');
        return bytes;
      }, close: () async {});
      await Future<void>.delayed(const Duration(milliseconds: 80));

      tD.acceptStreamWrappers.add((stream) => _CloseOnWriteStream(stream));
      tE.acceptStreamWrappers.add((stream) => _CloseOnWriteStream(stream));
      final gotC = mC.contentReceived.firstWhere((e) => e.contentId == cid);
      final result = await mC.downloadContent(d, cid);
      expect(result, ContentDownloadResult.started);
      final ev = await gotC.timeout(const Duration(seconds: 20));
      expect(ev.contentId, cid);
      expect(await sC.loadFile(cid), data);
      expect(
        tC.openedStreamCount,
        greaterThanOrEqualTo(3),
        reason: 'C should try every known holder, not stop at retry budget 2',
      );
    },
  );

  test(
    'STREAM swarm range pull picks up a holder advertised after download start',
    () async {
      final data = _rnd(720000, 29); // 3 pieces at the default 256 KiB.
      final cid = ContentManifest.fromBytes('late-holder.bin', data).contentId;

      final c = _id(3);
      final d = _id(4);
      final e = _id(5);
      final tC = _StreamLink(c);
      final tD = _StreamLink(d);
      final tE = _StreamLink(e);
      final sC = HiddenVolumeStorage(_mem());
      final sD = HiddenVolumeStorage(_mem());
      final sE = HiddenVolumeStorage(_mem());
      await sC.open(password: 'c', createIfMissing: true);
      await sD.open(password: 'd', createIfMissing: true);
      await sE.open(password: 'e', createIfMissing: true);
      final mC = MessagingService(
        tC,
        sC,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamPullMaxAttempts: 12,
        // Explicit fanout keeps the single-source-at-start pull on the
        // range-swarm path — source refresh mid-download is what's under test.
        streamRangeParallelism: 3,
      )..start();
      final mD = MessagingService(
        tD,
        sD,
        contentPacing: Duration.zero,
        plainFileStream: true,
      )..start();
      final mE = MessagingService(
        tE,
        sE,
        contentPacing: Duration.zero,
        plainFileStream: true,
      )..start();
      addTearDown(() async {
        await mC.dispose();
        await mD.dispose();
        await mE.dispose();
        await sC.close();
        await sD.close();
        await sE.close();
      });

      await sC.upsertContact(
        Contact(nodeId: d, status: ContactStatus.accepted),
      );
      await sD.upsertContact(
        Contact(nodeId: c, status: ContactStatus.accepted),
      );
      await sC.upsertContact(
        Contact(nodeId: e, status: ContactStatus.accepted),
      );
      await sE.upsertContact(
        Contact(nodeId: c, status: ContactStatus.accepted),
      );
      await mC.setFileDownloadPolicy(
        mC.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      tC.routes[d.hex] = tD;
      tC.routes[e.hex] = tE;
      tD.routes[c.hex] = tC;
      tE.routes[c.hex] = tC;

      await mD.sendFileStreaming(
        c,
        'late-holder.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      // D has advertised the content, but every stream serve from D dies before
      // a manifest/piece can be read. The live holder E advertises only after C
      // already started downloading, so the range pull must refresh its source
      // set while retrying instead of staying pinned to the initial dead holder.
      for (var i = 0; i < 24; i++) {
        tD.acceptStreamWrappers.add((stream) => _CloseOnWriteStream(stream));
      }
      final eServeOffsets = <int>[];
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 120), () async {
          await mE.sendFileStreaming(c, 'late-holder.bin', data.length, (
            o,
            l,
          ) async {
            eServeOffsets.add(o);
            return Uint8List.sublistView(data, o, o + l);
          }, close: () async {});
          eServeOffsets.clear(); // ignore hashing reads from advertisement.
        }),
      );

      final gotC = mC.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(await mC.downloadContent(d, cid), ContentDownloadResult.started);
      final ev = await gotC.timeout(const Duration(seconds: 20));
      expect(ev.contentId, cid);
      expect(await sC.loadFile(cid), data);
      expect(
        eServeOffsets,
        isNotEmpty,
        reason: 'the late holder should be used for piece-range serving',
      );
    },
  );

  test(
    'STREAM range download survives a temporarily unavailable route at start',
    () async {
      final data = _rnd(700000, 113); // 3 pieces at the default 256 KiB.
      final cid = ContentManifest.fromBytes('route-flap.bin', data).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );

      await mA.sendFileStreaming(
        b,
        'route-flap.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      // The offer is already in B's UI, but the transport route disappears just
      // as the user taps Download (Wi-Fi -> cellular, NAT rebinding, daemon
      // reconnect, etc.). The range workers should keep retrying the consented
      // download and resume once the route is back instead of requiring another
      // user click.
      tA.peer = null;
      tB.peer = null;
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 300), () {
          tA.peer = tB;
          tB.peer = tA;
        }),
      );

      final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      final ev = await got.timeout(const Duration(seconds: 20));

      expect(ev.contentId, cid);
      expect(await sB.loadFile(cid), data);
      expect(
        tB.openStreamAttemptCount,
        greaterThan(tB.openedStreamCount),
        reason: 'at least one stream open should have hit the down route first',
      );
    },
  );

  test(
    'STREAM range download resumes after a mid-transfer route flap',
    () async {
      await mA.dispose();
      await mB.dispose();
      mA = MessagingService(
        tA,
        sA,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamRangeParallelism: 1,
        streamRangeTargetBytes: ContentManifest.defaultPieceSize,
        streamPullMaxAttempts: 8,
      )..start();
      mB = MessagingService(
        tB,
        sB,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamRangeParallelism: 1,
        streamRangeTargetBytes: ContentManifest.defaultPieceSize,
        streamPullMaxAttempts: 8,
      )..start();

      final data = _rnd(ContentManifest.defaultPieceSize * 3 + 777, 127);
      final cid = ContentManifest.fromBytes(
        'mid-route-flap.bin',
        data,
      ).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );

      await mA.sendFileStreaming(
        b,
        'mid-route-flap.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      var flapped = false;
      tA.acceptStreamWrappers.add(
        (stream) => _OnCloseStream(
          stream,
          onClose: () {
            if (flapped) return;
            flapped = true;
            tA.peer = null;
            tB.peer = null;
            unawaited(
              Future<void>.delayed(const Duration(milliseconds: 350), () {
                tA.peer = tB;
                tB.peer = tA;
              }),
            );
          },
        ),
      );

      final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      final ev = await got.timeout(const Duration(seconds: 20));

      expect(ev.contentId, cid);
      expect(await sB.loadFile(cid), data);
      expect(flapped, isTrue, reason: 'the synthetic route flap should run');
      expect(
        tB.openStreamAttemptCount,
        greaterThan(tB.openedStreamCount),
        reason: 'at least one retry should hit the down route mid-transfer',
      );
    },
  );

  test(
    'STREAM reoffer resumes a parked encrypted download on range streams',
    () async {
      final data = _rnd(700000, 67); // 3 pieces at the default 256 KiB.
      final cid = ContentManifest.fromBytes(
        'reoffer-range.bin',
        data,
      ).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );

      // A serves the file, but the original manifest advertisement is lost
      // before B sees it. B will have to request a re-advertise.
      tA.peer = null;
      await mA.sendFileStreaming(
        b,
        'reoffer-range.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      tA.peer = tB;
      await Future<void>.delayed(const Duration(milliseconds: 80));

      // The first stream-open attempt fails like a cold/stale anonymous circuit,
      // so downloadContent parks the request and asks for a reoffer. Once the
      // manifest arrives, it must continue on the fast range-stream path instead
      // of falling back to the old datagram piece sender.
      tB.openStreamFailures = 1;
      final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(
        await mB.downloadContent(a, cid),
        ContentDownloadResult.requestedReoffer,
      );
      final ev = await got.timeout(const Duration(seconds: 20));

      expect(ev.contentId, cid);
      expect(await sB.loadFile(cid), data);
      expect(
        tB.openedStreamCount,
        greaterThanOrEqualTo(1),
        reason:
            'reoffered manifests should restart parked downloads via range streams',
      );
    },
  );

  test(
    'STREAM reoffer resumes a parked plaintext download on range streams',
    () async {
      final data = _rnd(700000, 73); // 3 pieces at the default 256 KiB.
      final cid = ContentManifest.fromBytes(
        'reoffer-plain.bin',
        data,
      ).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );

      tA.peer = null;
      await mA.sendFileStreaming(
        b,
        'reoffer-plain.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      tA.peer = tB;
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final dir = await Directory.systemTemp.createTemp('xveil-reoffer-plain');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final dest = '${dir.path}/reoffer-plain.bin';
      final raf = await File(dest).open(mode: FileMode.write);
      // Two failures: the pipelined direct-pull attempt eats one and the
      // manifest probe the other — only then does the plaintext save park
      // behind the reoffer control path this test exercises. (A single
      // transient failure now recovers within the same call via the probe.)
      tB.openStreamFailures = 2;

      final got = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      final r = await mB.downloadContentToFile(
        a,
        cid,
        dest,
        write: (offset, bytes) async {
          await raf.setPosition(offset);
          await raf.writeFrom(bytes);
        },
        close: () async {
          await raf.close();
        },
      );
      expect(r, ContentDownloadResult.requestedReoffer);
      final ev = await got.timeout(const Duration(seconds: 20));

      expect(ev.savedToPath, dest);
      expect(await File(dest).readAsBytes(), data);
      expect(await sB.hasFile(cid), isFalse);
      expect(
        tB.openedStreamCount,
        greaterThanOrEqualTo(1),
        reason:
            'plaintext reoffers should also use range streams, not datagrams',
      );
    },
  );

  test(
    'STREAM reoffer asks every stored holder when live manifest is gone',
    () async {
      final data = _rnd(700000, 101); // 3 pieces at the default 256 KiB.
      final cid = ContentManifest.fromBytes(
        'multi-reoffer.bin',
        data,
      ).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );

      // A seeds B first; B becomes a verified independent holder.
      await mA.sendFileStreaming(
        b,
        'multi-reoffer.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final gotB = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      await gotB.timeout(const Duration(seconds: 20));
      expect(await sB.loadFile(cid), data);

      final c = _id(3);
      final tC = _StreamLink(c);
      final sC = HiddenVolumeStorage(_mem());
      await sC.open(password: 'c', createIfMissing: true);
      MessagingService newReceiver() => MessagingService(
        tC,
        sC,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamPullMaxAttempts: 6,
        streamRangeParallelism: 3,
      )..start();
      var mC = newReceiver();
      addTearDown(() async {
        await mC.dispose();
        await sC.close();
      });

      await sA.upsertContact(
        Contact(nodeId: c, status: ContactStatus.accepted),
      );
      await sB.upsertContact(
        Contact(nodeId: c, status: ContactStatus.accepted),
      );
      await sC.upsertContact(
        Contact(nodeId: a, status: ContactStatus.accepted),
      );
      await sC.upsertContact(
        Contact(nodeId: b, status: ContactStatus.accepted),
      );
      await mC.setFileDownloadPolicy(
        mC.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      tA.routes[c.hex] = tC;
      tB.routes[c.hex] = tC;
      tC.routes[a.hex] = tA;
      tC.routes[b.hex] = tB;

      // C learns A and B as persisted sources for the same contentId.
      await mA.sendFileStreaming(
        c,
        'multi-reoffer.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      final bServeOffsets = <int>[];
      await mB.sendFileStreaming(c, 'multi-reoffer.bin', data.length, (
        o,
        l,
      ) async {
        bServeOffsets.add(o);
        final bytes = await sB.readFileRange(cid, o, l);
        if (bytes == null) throw StateError('stored blob missing');
        return bytes;
      }, close: () async {});
      bServeOffsets.clear(); // ignore manifest hashing reads.
      await Future<void>.delayed(const Duration(milliseconds: 80));

      // Drop the live _offered map on C. A's route back to C is removed, so a
      // reoffer sent only to the tapped/original peer would strand the download.
      await mC.dispose();
      mC = newReceiver();
      await mC.setFileDownloadPolicy(
        mC.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      tA.routes.remove(c.hex);

      // Simulate a cold anonymous circuit: direct manifest-over-stream attempts
      // to A and B both fail, forcing the reoffer fallback. The fallback must
      // send the request to B too, using stored source discovery.
      tC.openStreamFailures = 2;
      final gotC = mC.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(
        await mC.downloadContent(a, cid),
        ContentDownloadResult.requestedReoffer,
      );
      final ev = await gotC.timeout(const Duration(seconds: 20));

      expect(ev.contentId, cid);
      expect(await sC.loadFile(cid), data);
      expect(
        bServeOffsets,
        isNotEmpty,
        reason: 'B must answer the multi-source reoffer and serve ranges',
      );
    },
  );

  test(
    'STREAM swarm resume switches to another holder after partial payload',
    () async {
      final data = _rnd(700000, 31); // 3 pieces at the default 256 KiB.
      final cid = ContentManifest.fromBytes('cross-source.bin', data).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );

      // A fully seeds B first, so B can later act as an independent holder.
      await mA.sendFileStreaming(
        b,
        'cross-source.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final gotB = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      await gotB.timeout(const Duration(seconds: 20));
      expect(await sB.loadFile(cid), data);

      final c = _id(3);
      final tC = _StreamLink(c);
      final sC = HiddenVolumeStorage(_mem());
      await sC.open(password: 'c', createIfMissing: true);
      MessagingService newReceiver() => MessagingService(
        tC,
        sC,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamPayloadIdleTimeout: const Duration(milliseconds: 120),
        streamPullMaxAttempts: 2,
      )..start();
      var mC = newReceiver();
      addTearDown(() async {
        await mC.dispose();
        await sC.close();
      });

      await sA.upsertContact(
        Contact(nodeId: c, status: ContactStatus.accepted),
      );
      await sB.upsertContact(
        Contact(nodeId: c, status: ContactStatus.accepted),
      );
      await sC.upsertContact(
        Contact(nodeId: a, status: ContactStatus.accepted),
      );
      await sC.upsertContact(
        Contact(nodeId: b, status: ContactStatus.accepted),
      );
      await mC.setFileDownloadPolicy(
        mC.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      tC.routes[a.hex] = tA;
      tC.routes[b.hex] = tB;
      tA.routes[c.hex] = tC;
      tB.routes[c.hex] = tC;

      // C learns two holders for the same contentId, in order: A then B.
      await mA.sendFileStreaming(
        c,
        'cross-source.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      final bServeOffsets = <int>[];
      await mB.sendFileStreaming(c, 'cross-source.bin', data.length, (
        o,
        l,
      ) async {
        bServeOffsets.add(o);
        final bytes = await sB.readFileRange(cid, o, l);
        if (bytes == null) throw StateError('stored blob missing');
        return bytes;
      }, close: () async {});
      bServeOffsets.clear(); // ignore manifest hashing reads.
      await Future<void>.delayed(const Duration(milliseconds: 80));

      // Simulate an app/service restart after receiving the offers: the
      // in-memory _offered source set is gone, so C must rediscover candidate
      // holders from persisted incoming file-offer messages.
      await mC.dispose();
      mC = newReceiver();
      await mC.setFileDownloadPolicy(
        mC.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );

      // A's first stream sends enough for C to verify piece 0, then blackholes.
      // C must retry B with a resume offset instead of restarting at byte 0.
      tA.acceptStreamWrappers.add(
        (stream) => _BlackholeWriteStream(stream, passBytes: 350 * 1024),
      );

      final gotC = mC.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(await mC.downloadContent(a, cid), ContentDownloadResult.started);
      final ev = await gotC.timeout(const Duration(seconds: 20));
      expect(ev.contentId, cid);
      expect(await sC.loadFile(cid), data);
      expect(tC.openedStreamCount, greaterThanOrEqualTo(2));
      expect(
        bServeOffsets,
        isNotEmpty,
        reason: 'the second holder should have served the resumed tail',
      );
      expect(
        bServeOffsets.first,
        ContentManifest.defaultPieceSize,
        reason:
            'cross-source retry should resume after the verified first piece',
      );
    },
  );

  test('STREAM download to an UNENCRYPTED file writes the plaintext + nothing '
      'in the app', () async {
    await mB.dispose();
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
      streamRangeParallelism: 2,
    )..start();
    final data = _rnd(400000, 9);
    final cid = ContentManifest.fromBytes('clip.bin', data).contentId;
    await mB.setFileDownloadPolicy(
      mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
    );
    await mA.sendFileStreaming(
      b,
      'clip.bin',
      data.length,
      (o, l) async => Uint8List.sublistView(data, o, o + l),
      close: () async {},
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));

    final dir = await Directory.systemTemp.createTemp('xveil-stream');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final dest = '${dir.path}/clip.bin';
    final raf = await File(dest).open(mode: FileMode.write);
    final closing = Completer<void>();
    final allowClose = Completer<void>();
    final completed = Completer<void>();
    final subscription = mB.contentProgress
        .where((e) => e.contentId == cid && e.done == data.length)
        .take(1)
        .listen((_) => completed.complete());
    addTearDown(subscription.cancel);
    final got = mB.contentReceived.first;
    got.ignore();
    final r = await mB.downloadContentToFile(
      a,
      cid,
      dest,
      write: (offset, bytes) async {
        await raf.setPosition(offset);
        await raf.writeFrom(bytes);
      },
      close: () async {
        closing.complete();
        await allowClose.future;
        await raf.close();
      },
    );
    try {
      expect(r, ContentDownloadResult.started);
      await closing.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(Duration.zero);
      expect(completed.isCompleted, isFalse);
    } finally {
      allowClose.complete();
    }
    final ev = await got.timeout(const Duration(seconds: 20));
    await completed.future.timeout(const Duration(seconds: 5));
    expect(ev.savedToPath, dest);
    expect(await File(dest).readAsBytes(), data);
    expect(
      tB.openedStreamCount,
      greaterThanOrEqualTo(1),
      reason: 'save-to-file should use range streams when it has a live offer',
    );
    expect(
      await sB.hasFile(cid),
      isFalse,
      reason: 'plaintext-to-file keeps nothing',
    );
  });

  test(
    'save after restart follows the holder that supplied the manifest',
    () async {
      final c = _id(3);
      final tC = _StreamLink(c)..peer = tB;
      tB.routes[c.hex] = tC;
      final sC = HiddenVolumeStorage(_mem());
      await sC.open(password: 'c', createIfMissing: true);
      final mC = MessagingService(tC, sC, contentPacing: Duration.zero)
        ..start();
      addTearDown(() async {
        await mC.dispose();
        await sC.close();
      });
      await sB.upsertContact(
        Contact(nodeId: c, status: ContactStatus.accepted),
      );
      await sC.upsertContact(
        Contact(nodeId: b, status: ContactStatus.accepted),
      );

      final data = _rnd(100000, 610);
      const name = 'save-after-restart.bin';
      final cid = await advertiseFromA(data, name: name);
      await mC.sendFileStreaming(
        b,
        name,
        data.length,
        (offset, length) async =>
            Uint8List.sublistView(data, offset, offset + length),
        close: () async {},
      );
      final offerWait = Stopwatch()..start();
      while (!(await sB.loadMessages(
            c.hex,
          )).any((message) => message.fileContentId == cid) &&
          offerWait.elapsed < const Duration(seconds: 2)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(
        (await sB.loadMessages(
          c.hex,
        )).any((message) => message.fileContentId == cid),
        isTrue,
      );
      await mB.dispose();
      mB = MessagingService(
        tB,
        sB,
        contentPacing: Duration.zero,
        plainFileStream: true,
      )..start();
      for (var i = 0; i < 2; i++) {
        tA.acceptStreamWrappers.add(
          (stream) => _BlackholeWriteStream(stream, passBytes: 0),
        );
      }
      final saved = Uint8List(data.length);
      const dest = '/virtual/save-after-restart.bin';
      final received = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      received.ignore();
      expect(
        await mB
            .downloadContentToFile(
              a,
              cid,
              dest,
              write: (offset, bytes) async =>
                  saved.setRange(offset, offset + bytes.length, bytes),
              close: () async {},
            )
            .timeout(const Duration(seconds: 3)),
        ContentDownloadResult.started,
      );
      final event = await received.timeout(const Duration(seconds: 3));
      expect(event.savedToPath, dest);
      expect(saved, data);
      expect(tB.openStreamAttemptsByPeer, {a.hex: 1, c.hex: 2});
      final closing = Stopwatch()..start();
      while (tB.localStreamCloses != 3 &&
          closing.elapsed < const Duration(seconds: 2)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(tB.localStreamCloses, 3);
    },
  );

  test('STREAM download-to-file from ONE holder pipelines manifest+data on a '
      'single stream (no standalone manifest probe round)', () async {
    final data = _rnd(600000, 17); // ~3 pieces
    final cid = ContentManifest.fromBytes('pipe.bin', data).contentId;
    await mB.setFileDownloadPolicy(
      mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
    );
    await mA.sendFileStreaming(
      b,
      'pipe.bin',
      data.length,
      (o, l) async => Uint8List.sublistView(data, o, o + l),
      close: () async {},
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));

    final dir = await Directory.systemTemp.createTemp('xveil-pipeline');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final dest = '${dir.path}/pipe.bin';
    final raf = await File(dest).open(mode: FileMode.write);
    tB.openStreamAttemptCount = 0;
    final got = mB.contentReceived.first;
    final r = await mB.downloadContentToFile(
      a,
      cid,
      dest,
      write: (offset, bytes) async {
        await raf.setPosition(offset);
        await raf.writeFrom(bytes);
      },
      close: () async {
        await raf.close();
      },
    );
    expect(r, ContentDownloadResult.started);
    final ev = await got.timeout(const Duration(seconds: 20));
    expect(ev.savedToPath, dest);
    expect(await File(dest).readAsBytes(), data);
    expect(
      tB.openStreamAttemptCount,
      1,
      reason:
          'a single-holder plain-file download must ride ONE stream — the '
          'manifest arrives as the pull stream header, so a separate '
          'manifest-probe open is a wasted serialized onion round trip',
    );
  });

  test(
    'STREAM download-to-file from any holder falls through to a verified seeder',
    () async {
      final data = _rnd(700000, 89); // 3 pieces at the default 256 KiB.
      final cid = ContentManifest.fromBytes('plain-any.bin', data).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );

      // A seeds B first; B becomes an independent verified holder that can
      // serve from its stored blob rather than the original source handle.
      await mA.sendFileStreaming(
        b,
        'plain-any.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final gotB = mB.contentReceived.firstWhere((e) => e.contentId == cid);
      expect(await mB.downloadContent(a, cid), ContentDownloadResult.started);
      await gotB.timeout(const Duration(seconds: 20));
      expect(await sB.loadFile(cid), data);

      final c = _id(3);
      final d = _id(4);
      final tC = _StreamLink(c);
      final tD = _StreamLink(d);
      final sC = HiddenVolumeStorage(_mem());
      final sD = HiddenVolumeStorage(_mem());
      await sC.open(password: 'c', createIfMissing: true);
      await sD.open(password: 'd', createIfMissing: true);
      final mC = MessagingService(
        tC,
        sC,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamPullMaxAttempts: 6,
        streamRangeParallelism: 3,
      )..start();
      final mD = MessagingService(
        tD,
        sD,
        contentPacing: Duration.zero,
        plainFileStream: true,
      )..start();
      addTearDown(() async {
        await mC.dispose();
        await mD.dispose();
        await sC.close();
        await sD.close();
      });

      await sC.upsertContact(
        Contact(nodeId: d, status: ContactStatus.accepted),
      );
      await sD.upsertContact(
        Contact(nodeId: c, status: ContactStatus.accepted),
      );
      await sC.upsertContact(
        Contact(nodeId: b, status: ContactStatus.accepted),
      );
      await sB.upsertContact(
        Contact(nodeId: c, status: ContactStatus.accepted),
      );
      await mC.setFileDownloadPolicy(
        mC.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      tC.routes[d.hex] = tD;
      tC.routes[b.hex] = tB;
      tD.routes[c.hex] = tC;
      tB.routes[c.hex] = tC;

      // C learns D first, but D's accepted streams die before payload. B then
      // advertises the same contentId and must be used as the healthy seeder.
      await mD.sendFileStreaming(
        c,
        'plain-any.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      final bServeOffsets = <int>[];
      await mB.sendFileStreaming(c, 'plain-any.bin', data.length, (o, l) async {
        bServeOffsets.add(o);
        final bytes = await sB.readFileRange(cid, o, l);
        if (bytes == null) throw StateError('stored blob missing');
        return bytes;
      }, close: () async {});
      bServeOffsets.clear(); // ignore manifest hashing reads.
      await Future<void>.delayed(const Duration(milliseconds: 80));

      for (var i = 0; i < 24; i++) {
        tD.acceptStreamWrappers.add((stream) => _CloseOnWriteStream(stream));
      }

      final dir = await Directory.systemTemp.createTemp('xveil-plain-any');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final dest = '${dir.path}/plain-any.bin';
      final raf = await File(dest).open(mode: FileMode.write);
      final gotC = mC.contentReceived.firstWhere((e) => e.contentId == cid);

      final r = await mC.downloadContentToFileFromAny(
        [d, b],
        cid,
        dest,
        write: (offset, bytes) async {
          await raf.setPosition(offset);
          await raf.writeFrom(bytes);
        },
        close: () async {
          await raf.close();
        },
      );
      expect(r, ContentDownloadResult.started);
      final ev = await gotC.timeout(const Duration(seconds: 20));

      expect(ev.savedToPath, dest);
      expect(await File(dest).readAsBytes(), data);
      expect(await sC.hasFile(cid), isFalse);
      expect(
        bServeOffsets,
        isNotEmpty,
        reason: 'the healthy verified holder should serve at least one range',
      );
      expect(
        tC.openedStreamCount,
        greaterThanOrEqualTo(2),
        reason: 'the receiver should try the dead holder and a healthy seeder',
      );
    },
  );

  test(
    'STREAM download-to-file does not report completion when every stream dies '
    'before payload',
    () async {
      await mA.dispose();
      await mB.dispose();
      mA = MessagingService(
        tA,
        sA,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamPayloadIdleTimeout: const Duration(milliseconds: 120),
        streamPullMaxAttempts: 1,
        streamRangeParallelism: 2,
        streamRangeTargetBytes: ContentManifest.defaultPieceSize,
      )..start();
      mB = MessagingService(
        tB,
        sB,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamPayloadIdleTimeout: const Duration(milliseconds: 120),
        streamPullMaxAttempts: 1,
        streamRangeParallelism: 2,
        streamRangeTargetBytes: ContentManifest.defaultPieceSize,
      )..start();

      final data = _rnd(400000, 79); // 2 pieces at the default 256 KiB.
      final cid = ContentManifest.fromBytes('dead-stream.bin', data).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      await mA.sendFileStreaming(
        b,
        'dead-stream.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      // Two range workers × three minimum attempts per piece, plus one
      // sequential fallback stream. Each accepted sender stream closes as soon
      // as the serve side tries to write the manifest length, so the receiver's
      // destination file exists but no verified payload is written.
      for (var i = 0; i < 7; i++) {
        tA.acceptStreamWrappers.add((stream) => _CloseOnWriteStream(stream));
      }
      tA.dropPieceChunks = true;

      final dir = await Directory.systemTemp.createTemp(
        'xveil-stream-dead-file',
      );
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final dest = '${dir.path}/dead-stream.bin';
      final raf = await File(dest).open(mode: FileMode.write);
      var completed = false;
      final doneSub = mB.contentReceived
          .where((e) => e.contentId == cid)
          .listen((_) => completed = true);
      addTearDown(doneSub.cancel);
      final failed = mB.contentDownloadFailed.firstWhere((c) => c == cid);

      final r = await mB.downloadContentToFile(
        a,
        cid,
        dest,
        write: (offset, bytes) async {
          await raf.setPosition(offset);
          await raf.writeFrom(bytes);
        },
        close: () async {
          await raf.close();
        },
      );
      expect(r, ContentDownloadResult.started);
      await failed.timeout(const Duration(seconds: 10));
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(
        completed,
        isFalse,
        reason: 'a failed plaintext download must not emit saved-path done',
      );
      expect(
        await mB.contentSavedPath(cid),
        isNull,
        reason: 'failed downloads must not make later taps open an empty file',
      );
      expect(await File(dest).length(), 0);
    },
  );

  test(
    'STREAM download-to-file does not report completion for a truncated source',
    () async {
      await mA.dispose();
      await mB.dispose();
      mA = MessagingService(
        tA,
        sA,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamPayloadIdleTimeout: const Duration(milliseconds: 120),
        streamPullMaxAttempts: 1,
        streamRangeParallelism: 2,
        streamRangeTargetBytes: ContentManifest.defaultPieceSize,
      )..start();
      mB = MessagingService(
        tB,
        sB,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamPayloadIdleTimeout: const Duration(milliseconds: 120),
        streamPullMaxAttempts: 1,
        streamRangeParallelism: 2,
        streamRangeTargetBytes: ContentManifest.defaultPieceSize,
      )..start();

      final pieceSize = ContentManifest.defaultPieceSize;
      final data = _rnd(pieceSize * 2 + 12345, 83);
      final cid = ContentManifest.fromBytes(
        'truncated-source.bin',
        data,
      ).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      var truncateTail = false;
      await mA.sendFileStreaming(b, 'truncated-source.bin', data.length, (
        o,
        l,
      ) async {
        if (truncateTail && o >= pieceSize) {
          throw StateError('synthetic source vanished at $o');
        }
        return Uint8List.sublistView(data, o, o + l);
      }, close: () async {});
      truncateTail = true;
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final dir = await Directory.systemTemp.createTemp(
        'xveil-stream-truncated-file',
      );
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final dest = '${dir.path}/truncated-source.bin';
      final raf = await File(dest).open(mode: FileMode.write);
      var completed = false;
      final doneSub = mB.contentReceived
          .where((e) => e.contentId == cid)
          .listen((_) => completed = true);
      addTearDown(doneSub.cancel);
      final failed = mB.contentDownloadFailed.firstWhere((c) => c == cid);

      final r = await mB.downloadContentToFile(
        a,
        cid,
        dest,
        write: (offset, bytes) async {
          await raf.setPosition(offset);
          await raf.writeFrom(bytes);
        },
        close: () async {
          await raf.close();
        },
      );
      expect(r, ContentDownloadResult.started);
      await failed.timeout(const Duration(seconds: 10));
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(
        completed,
        isFalse,
        reason: 'a truncated source must not emit saved-path done',
      );
      expect(await mB.contentSavedPath(cid), isNull);
      expect(
        await File(dest).length(),
        lessThan(data.length),
        reason:
            'the synthetic fault should leave a partial plaintext destination',
      );
    },
  );

  test(
    'STREAM download-to-file fails closed when the destination cannot finalise',
    () async {
      final data = _rnd(
        180000,
        89,
      ); // single-piece: exercises _runPull finalise
      final cid = ContentManifest.fromBytes('close-fails.bin', data).contentId;
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      await mA.sendFileStreaming(
        b,
        'close-fails.bin',
        data.length,
        (o, l) async => Uint8List.sublistView(data, o, o + l),
        close: () async {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final written = Uint8List(data.length);
      var writtenEnd = 0;
      var closeCount = 0;
      var completed = false;
      final doneSub = mB.contentReceived
          .where((e) => e.contentId == cid)
          .listen((_) => completed = true);
      addTearDown(doneSub.cancel);
      final failed = mB.contentDownloadFailed.firstWhere((c) => c == cid);

      final r = await mB.downloadContentToFile(
        a,
        cid,
        '/synthetic/close-fails.bin',
        write: (offset, bytes) async {
          written.setRange(offset, offset + bytes.length, bytes);
          writtenEnd = max(writtenEnd, offset + bytes.length);
        },
        close: () async {
          closeCount++;
          throw StateError('synthetic close failure');
        },
      );
      expect(r, ContentDownloadResult.started);
      await failed.timeout(const Duration(seconds: 10));
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(writtenEnd, data.length, reason: 'the payload itself arrived');
      expect(written, data);
      expect(closeCount, greaterThanOrEqualTo(1));
      expect(
        completed,
        isFalse,
        reason: 'a failed destination finalise must not emit completion',
      );
      expect(
        await mB.contentSavedPath(cid),
        isNull,
        reason: 'failed finalisation must not make later taps open the path',
      );
    },
  );

  test('STREAM download resumes on a fresh stream after payload idle', () async {
    await mA.dispose();
    await mB.dispose();
    mA = MessagingService(
      tA,
      sA,
      contentPacing: Duration.zero,
      plainFileStream: true,
      streamPayloadIdleTimeout: const Duration(milliseconds: 120),
      streamPullMaxAttempts: 4,
    )..start();
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
      streamPayloadIdleTimeout: const Duration(milliseconds: 120),
      streamPullMaxAttempts: 4,
    )..start();

    // The sender's first accepted stream blackholes after enough bytes for the
    // receiver to verify one 256 KiB piece, but before the full file arrives.
    tA.acceptStreamWrappers.add(
      (stream) => _BlackholeWriteStream(stream, passBytes: 350 * 1024),
    );

    final data = _rnd(700000, 13); // 3 pieces
    final cid = ContentManifest.fromBytes('resume.bin', data).contentId;
    await mB.setFileDownloadPolicy(
      mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
    );
    await mA.sendFileStreaming(
      b,
      'resume.bin',
      data.length,
      (o, l) async => Uint8List.sublistView(data, o, o + l),
      close: () async {},
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));

    // Drop the in-memory offer before downloading so this test keeps exercising
    // the legacy sequential stream resume path rather than the newer parallel
    // range-pull path, which needs a live manifest handle.
    await mB.dispose();
    mB = MessagingService(
      tB,
      sB,
      contentPacing: Duration.zero,
      plainFileStream: true,
      streamPayloadIdleTimeout: const Duration(milliseconds: 120),
      streamPullMaxAttempts: 4,
    )..start();

    final got = mB.contentReceived.first;
    final r = await mB.downloadContent(a, cid);
    expect(r, ContentDownloadResult.started);
    final ev = await got.timeout(const Duration(seconds: 8));
    expect(ev.contentId, cid);
    expect(
      tB.openedStreamCount,
      greaterThanOrEqualTo(2),
      reason: 'receiver should abandon the blackholed stream and retry',
    );
    expect(
      await sB.loadFile(cid),
      data,
      reason: 'resume stream must reconstruct the original bytes intact',
    );
  });

  for (final keepsProgressing in [true, false]) {
    test('sequential retries count only attempts without verified progress '
        '(keeps progressing: $keepsProgressing)', () async {
      await mB.dispose();
      mB = MessagingService(
        tB,
        sB,
        contentPacing: Duration.zero,
        plainFileStream: true,
        streamRangeEnabled: false,
        streamPayloadIdleTimeout: const Duration(milliseconds: 120),
        streamPullMaxAttempts: 2,
        p2pStreamAllowed: (_) async => false,
      )..start();
      const pieceSize = ContentManifest.defaultPieceSize;
      final bytes = _rnd(4 * pieceSize + 12345, 271);
      final cid = await advertiseFromA(bytes, name: 'repeated-resume.bin');
      tA.dropPieceChunks = true;
      for (var stream = 0; stream < 3; stream++) {
        final pass = keepsProgressing || stream == 0 ? 350 * 1024 : 32 * 1024;
        tA.acceptStreamWrappers.add(
          (stream) => _BlackholeWriteStream(stream, passBytes: pass),
        );
      }

      final output = Uint8List(bytes.length);
      final offsets = <int>[];
      final done = Future.any([
        mB.contentReceived
            .firstWhere((e) => e.contentId == cid)
            .then((_) => true),
        mB.contentDownloadFailed
            .firstWhere((id) => id == cid)
            .then((_) => false),
      ]).timeout(const Duration(seconds: 8));
      done.ignore();
      const path = 'mem://repeated-resume.bin';
      expect(
        await mB.downloadContentToFile(
          a,
          cid,
          path,
          write: (offset, piece) async {
            offsets.add(offset);
            output.setRange(offset, offset + piece.length, piece);
          },
          close: () async {},
        ),
        ContentDownloadResult.started,
      );
      expect(await done, keepsProgressing);
      if (keepsProgressing) {
        expect(offsets, [
          0,
          pieceSize,
          2 * pieceSize,
          3 * pieceSize,
          4 * pieceSize,
        ]);
        expect(tB.openedStreamCount, 4);
        expect(output, bytes);
        expect(await mB.contentSavedPath(cid), path);
      } else {
        expect(offsets, [0]);
        expect(tB.openedStreamCount, 3);
        expect(await mB.contentSavedPath(cid), isNull);
      }
    });
  }

  /// A RETRY MUST BE SERVED, OR A LOST CHUNK IS A LOST FILE.
  ///
  /// The re-request frame id is `creq:<contentId>` — stable per content, on
  /// purpose, so however often the re-request timer fires the sender's outbox
  /// holds one row for it. The receiving side's durable dedup read that
  /// stability as "I have already handled this frame" and, from the SECOND
  /// request onward, re-acked without serving.
  ///
  /// Measured on the four-device stand (2026-09-21): a 40 KB file was served
  /// once, three of its ten chunks arrived, and the 43 and 32 retries the two
  /// devices then made were answered with `re-ack … already stashed` instead of
  /// bytes. The sender still held the file and was simply never asked again in
  /// a way it would act on. Nothing on either side reported a fault.
  test(
    'a REPEATED content request is served again, not re-acked away',
    () async {
      final data = _rnd(48 * 1024, 77);
      final cid = await advertiseFromA(data, name: 'retry-me.bin');

      // Built by hand so the SECOND request is byte-identical to the first,
      // which is exactly what a retry is.
      Uint8List request() => pieceRequestEnvelope(
        contentId: cid,
        indices: [0],
      ).withFrameId('creq:$cid').encode();

      Future<int> chunksServed() async {
        tA.sentPayloads.clear();
        await mA.deliverInbound(
          InboundMessage(
            src: b,
            payload: request(),
            provenance: SenderProvenance.sessionPeer,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 250));
        var n = 0;
        for (final payload in tA.sentPayloads) {
          try {
            if (WireEnvelope.decode(payload).kind == WireKind.pieceChunk) n++;
          } catch (_) {}
        }
        return n;
      }

      expect(
        await chunksServed(),
        greaterThan(0),
        reason: 'the premise: the first request IS served',
      );
      expect(
        await chunksServed(),
        greaterThan(0),
        reason:
            'the retry was dropped as a duplicate and only re-acked, so a '
            'transfer that lost a chunk could never ask again',
      );
    },
  );

  for (final stream in [false, true]) {
    for (final malformed in [false, true]) {
      test(
        'a durable source recovers a corrupt manifest (stream=$stream malformed=$malformed)',
        () async {
          final workdir = await Directory.systemTemp.createTemp(
            'xveil-corrupt-manifest',
          );
          addTearDown(() => workdir.delete(recursive: true));
          await mB.setFileDownloadPolicy(
            mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
          );
          const name = 'manifest-recovery.bin';
          final bytes = _rnd(300000, 213);
          final source = await File(
            '${workdir.path}/$name',
          ).writeAsBytes(bytes);
          final cid = (await mA.sendFileStreaming(
            b,
            name,
            bytes.length,
            (offset, length) async =>
                Uint8List.sublistView(bytes, offset, offset + length),
            close: () async {},
            sourcePath: source.path,
          ))!;
          await mA.dispose();
          final unrelated = ContentManifest.fromBytes('other.bin', bytes);
          await sA.storeFile(
            '$kContentManifestFilePrefix$cid',
            malformed
                ? Uint8List.fromList([0xff])
                : Uint8List.fromList(
                    utf8.encode(jsonEncode(unrelated.toJson())),
                  ),
          );
          mA = MessagingService(tA, sA, contentPacing: Duration.zero)
            ..sourceOpener = veilSourceOpener
            ..start();

          if (stream) {
            final client = (await tB.openStream(a))!;
            try {
              await client.write(
                Uint8List(48)..setAll(0, [
                  for (var i = 0; i < cid.length; i += 2)
                    int.parse(cid.substring(i, i + 2), radix: 16),
                ]),
              );
              final response = BytesBuilder(copy: false);
              while (true) {
                final block = await client.read().timeout(
                  const Duration(seconds: 4),
                );
                if (block.isEmpty) break;
                response.add(block);
              }
              final raw = response.takeBytes();
              expect(raw.length, greaterThan(4));
              final manifestEnd = 4 + ByteData.sublistView(raw).getUint32(0);
              final manifest = ContentManifest.fromJson(
                jsonDecode(
                      utf8.decode(Uint8List.sublistView(raw, 4, manifestEnd)),
                    )
                    as Map<String, dynamic>,
              );
              expect(manifest?.contentId, cid);
              expect(Uint8List.sublistView(raw, manifestEnd), bytes);
            } finally {
              await client.close();
            }
          } else {
            final received = tB
                .messages()
                .firstWhere((message) {
                  final envelope = WireEnvelope.decode(message.payload);
                  return envelope.kind == WireKind.pieceChunk &&
                      parsePieceChunk(envelope.body).contentId == cid;
                })
                .timeout(const Duration(seconds: 4));
            final delivered = expectLater(received, completes);
            await mA.deliverInbound(
              InboundMessage(
                src: b,
                payload: pieceRequestEnvelope(
                  contentId: cid,
                  indices: [0],
                ).withFrameId('creq:$cid').encode(),
                provenance: SenderProvenance.sessionPeer,
              ),
            );
            await delivered;
          }
        },
      );
    }
  }

  /// NOT SERVING IT RIGHT NOW IS NOT THE SAME AS NOT HAVING IT.
  ///
  /// The serve registry is in RAM, so a restart empties it — while the
  /// manifest, the durable source record and often the stored blob all survive
  /// on disk. The STREAM serve already walks that ladder; the datagram piece
  /// path answered UNSERVED, and a peer that can only keep asking kept asking
  /// forever.
  ///
  /// Measured on the stand (2026-09-21): after the sender restarted it still
  /// reported `hasBlob:true` for the content and still refused every request
  /// for it with `pieceRequest for UNSERVED … (ignored)`.
  test(
    'a piece request after the sender restarted is served from disk',
    () async {
      final workdir = await Directory.systemTemp.createTemp('xveil-piece-src');
      addTearDown(() => workdir.delete(recursive: true));
      await mB.setFileDownloadPolicy(
        mB.fileDownloadPolicy.copyWith(autoMaxBytes: 0),
      );
      mA.sourceOpener = veilSourceOpener;

      final bytes = _rnd(40 * 1024, 91);
      await File('${workdir.path}/restarted.bin').writeAsBytes(bytes);
      await mA.sendFileStreaming(
        b,
        'restarted.bin',
        bytes.length,
        (o, l) async => Uint8List.sublistView(bytes, o, o + l),
        close: () async {},
        sourcePath: '${workdir.path}/restarted.bin',
      );
      await Future<void>.delayed(const Duration(milliseconds: 120));
      final cid = ContentManifest.fromBytes('restarted.bin', bytes).contentId;

      // Restart the sender: the serve registry is gone, the container is not.
      await mA.dispose();
      final mA2 =
          MessagingService(
              tA,
              sA,
              contentPacing: Duration.zero,
              plainFileStream: true,
            )
            ..sourceOpener = veilSourceOpener
            ..start();
      addTearDown(mA2.dispose);

      tA.sentPayloads.clear();
      await mA2.deliverInbound(
        InboundMessage(
          src: b,
          payload: pieceRequestEnvelope(
            contentId: cid,
            indices: [0],
          ).withFrameId('creq:$cid').encode(),
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));

      var chunks = 0;
      for (final payload in tA.sentPayloads) {
        try {
          if (WireEnvelope.decode(payload).kind == WireKind.pieceChunk) {
            chunks++;
          }
        } catch (_) {}
      }
      expect(
        chunks,
        greaterThan(0),
        reason:
            'the sender still held the file and still refused to serve it, '
            'because the only record it consulted lives in RAM',
      );

      // CONTROL: content this device genuinely does not hold is still refused,
      // or "re-open from disk" would become "serve anything anyone names".
      tA.sentPayloads.clear();
      const unknown =
          '0000000000000000000000000000000000000000000000000000000000000001';
      await mA2.deliverInbound(
        InboundMessage(
          src: b,
          payload: pieceRequestEnvelope(
            contentId: unknown,
            indices: [0],
          ).withFrameId('creq:$unknown').encode(),
          provenance: SenderProvenance.sessionPeer,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      for (final payload in tA.sentPayloads) {
        try {
          expect(
            WireEnvelope.decode(payload).kind,
            isNot(WireKind.pieceChunk),
            reason:
                'a request for content we never had was answered with bytes',
          );
        } catch (_) {}
      }
    },
  );
}
