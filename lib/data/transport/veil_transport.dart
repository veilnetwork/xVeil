import 'dart:typed_data';

import '../../core/ids.dart';

/// A local IPC lane has ended; reconnecting the overlay does not revive it.
enum LocalIpcLane { chat, realtime, mailbox, capability, media, files, sibling }

class LocalIpcClosed implements Exception {
  const LocalIpcClosed(this.lane, [this.reason]);
  final LocalIpcLane lane;
  final int? reason;
  @override
  String toString() => 'local IPC connection closed (${lane.name}, ${reason ?? 'unknown'})';
}

abstract interface class LocalIpcHealthTransport {
  Stream<Map<LocalIpcLane, int?>> localIpcFailures();
}

/// How much this device actually KNOWS about an [InboundMessage.src], as
/// opposed to what the frame merely claimed.
///
/// Mirrors veil's `SenderProvenance`, which since veil `2e5471cc` travels to
/// the app as the trailing byte of `AppDeliverPayload`. Before that, every
/// delivery path put the same untyped 32 bytes in front of the app, so a
/// contact's message and a stranger's frame that merely NAMED that contact were
/// indistinguishable — audit X/V-01. Any node on the network could hand this
/// device a frame carrying an accepted contact's node id, and it arrived AS
/// that contact.
///
/// The levels are a hierarchy of evidence, not of importance. Only [claimed]
/// means "nothing at all stands behind this name".
enum SenderProvenance {
  /// Nothing corroborates the claim. NEVER a basis for an authorization
  /// decision — and not a synonym for "hostile": this is the normal, correct
  /// level for the anonymous meta-E2E path and for anything relayed. ML-KEM
  /// seals to a PUBLISHED key, so it buys confidentiality and never origin;
  /// anyone can name anyone. An anonymous message from a stranger is a
  /// supported thing. A stranger wearing a contact's name is not.
  claimed,

  /// The message never left this device; `src` is our own node id.
  localIpc,

  /// `src` is the authenticated session peer that handed us the frame — the
  /// sender speaking for itself, not a name carried through it.
  sessionPeer,

  /// `src` is proven by a signature over this very message, checked against the
  /// sender's identity document.
  signed;

  /// Parse veil's wire byte. Anything unrecognised reads as [claimed] — the
  /// fail-closed direction, and the only safe one: a reader that does not
  /// understand some future level must treat the identity as unverified, never
  /// as proven.
  static SenderProvenance fromWire(int byte) => switch (byte) {
    1 => localIpc,
    2 => sessionPeer,
    3 => signed,
    _ => claimed,
  };

  /// Whether something the sender could not choose backs `src` up, so a
  /// decision may rest on it. False for [claimed] alone.
  bool get isAuthenticated => this != SenderProvenance.claimed;
}

/// A message received from a peer over the overlay network.
class InboundMessage {
  const InboundMessage({
    required this.src,
    required this.payload,
    this.replyId = 0,
    this.provenance = SenderProvenance.claimed,
    this.onDeclined,
    this.srcDevice,
  });
  final NodeId src;
  final Uint8List payload;

  /// The DEVICE this came from, when the node proved one — a direct session
  /// proves its peer device. [src] names an identity, a family of devices;
  /// this names which member to ANSWER. An acknowledgement sent to [src]
  /// reached whichever sibling routing picked, and the device that had sent
  /// kept re-sending into a flood of misrouted acks (stand, 2026-09-23). For
  /// replies only, never for authorization. Null when the path could not say.
  final NodeId? srcDevice;

  /// What this device knows about [src] (audit X/V-01). Defaults to
  /// [SenderProvenance.claimed] on purpose: a construction site that says
  /// nothing has, by definition, verified nothing, and the default must be the
  /// one that cannot be mistaken for proof.
  final SenderProvenance provenance;

  /// Opaque, TTL-bounded handle to a one-time anonymous reply path the SENDER
  /// embedded with this message (non-zero only when they used [sendWithReply]).
  /// Answering via [VeilTransport.sendReply] routes back over the sender's
  /// already-built rendezvous circuit — no fresh resolve + circuit-build, no
  /// public ad either side — so a delivery ACK returns in ~half the round-trip.
  /// 0 = not repliable (fall back to a normal anonymous [VeilTransport.send]).
  final int replyId;

  /// Called when the receiver refuses this frame on grounds that are LOCAL to
  /// THIS DEVICE — the frame was intelligible, authenticated and addressed
  /// here, and was dropped anyway because of what this device happens to know
  /// right now (most of all: the sender is not an accepted contact HERE).
  ///
  /// It exists for exactly one caller, the mailbox drain, and for exactly one
  /// decision: whether to ACK the blob that carried the frame. An ack names a
  /// content id, so the relay deletes EVERY replica under it — including the
  /// copies the sender deposited for this identity's OTHER devices. A device
  /// that dropped the message must therefore not ack it: a sibling that HAS
  /// accepted the contact would otherwise find an empty mailbox (F54, measured
  /// live — a freshly linked device silently deleted mail the accepting device
  /// never received).
  ///
  /// NOT for refusals the whole identity would agree with — a blocked sender, a
  /// message already stored, a message deliberately deleted here. Those are
  /// decisions, they travel between devices, and their blob SHOULD be acked
  /// away.
  ///
  /// Null on the live transport path: nothing there is waiting on a verdict,
  /// and a live frame that is dropped costs the sender a retransmit, not a
  /// deletion.
  final void Function(String reason)? onDeclined;
}

/// Session state of a peer, mapped from veil's wire bytes. [active] = a live
/// session right now; [connecting] = handshaking; [closed] = was connected and
/// has dropped; [unknown] = state byte not recognised.
enum PeerState { connecting, active, closed, unknown }

/// Which side opened the session.
enum PeerDirection { inbound, outbound, unknown }

/// One peer the node knows about — a point-in-time snapshot from the transport.
/// veil reports no timestamp, so [lastSeen] is stamped by the app the moment it
/// observed this peer (honest "last seen BY THIS DEVICE", not a node clock).
class PeerInfo {
  const PeerInfo({
    required this.nodeId,
    required this.state,
    required this.direction,
    required this.transport,
    this.lastSeen,
    this.relayCapable,
  });

  final NodeId nodeId;
  final PeerState state;
  final PeerDirection direction;

  /// Transport URI the session uses (e.g. `obfs4-tcp://…`, `tcp://…`). May be
  /// empty if the node didn't report one.
  final String transport;

  /// When this device last observed the peer active. Null until first seen.
  final DateTime? lastSeen;

  /// Whether the peer advertised in its handshake that it relays anonymity
  /// circuits — the only kind of peer a mailbox can register with. Null when
  /// the node does not know, which is NOT false: keep such a peer.
  final bool? relayCapable;

  bool get isActive => state == PeerState.active;

  PeerInfo copyWith({PeerState? state, DateTime? lastSeen}) => PeerInfo(
    nodeId: nodeId,
    state: state ?? this.state,
    direction: direction,
    transport: transport,
    lastSeen: lastSeen ?? this.lastSeen,
    relayCapable: relayCapable,
  );
}

/// Coarse OS attachment only; never an SSID, IP address or interface name.
enum NetworkAttachment {
  /// The OS reports a network whose transport is unclassified (e.g. VPN).
  unknown,
  wifi,
  cellular,
  ethernet,
  offline,
}

/// Optional control plane for a transport backed by a running local node.
abstract interface class NetworkChangeTransport {
  /// Observe a new OS attachment or revision without waiting on node IPC.
  void observeNetworkAttachment(NetworkAttachment attachment);

  Future<void> networkChanged(NetworkAttachment attachment);
}

/// Optional revision of the local network path. A change invalidates a
/// previous stream's reachability result, but never grants direct consent.
abstract interface class NetworkPathRevision {
  int get networkChangeGeneration;
}

/// Local notifications that an authenticated overlay session can carry data.
/// A session may be admitted while the visible peer count stays positive.
abstract interface class OverlaySessionAdmissionTransport {
  Stream<void> get overlaySessionAdmissions;
}

/// Port over the veil overlay network's messaging surface.
///
/// The real adapter wraps `veil_flutter`'s `VeilClient`/`AppHandle`
/// (`bindNamed` + `send`/`messages`, with mailbox fallback for offline
/// peers). A loopback fake implements the same contract so the messenger UI
/// and chat logic are built and tested without the native stack.
abstract interface class VeilTransport {
  /// 32-byte node id of the local identity, once the node is connected.
  Future<NodeId> nodeId();

  /// Send an opaque application payload to [dst]. Resolves when the node has
  /// accepted it for delivery (not when the peer has received it).
  ///
  /// When [anonymous] is true, the message is routed over an onion rendezvous
  /// circuit that hides the sender's network location (resolving [dst]'s
  /// rendezvous ad and sealing an introduce).
  ///
  /// The safety guarantee is NO CLEARNET FALLBACK: an anonymous send is *only*
  /// ever attempted over the onion path — it never quietly degrades to a
  /// location-revealing clearnet send, a leak that for this threat model must
  /// never happen behind the user's back. It is NOT synchronously fail-fast:
  /// the call resolves once the node has accepted the command (the IPC send is
  /// fire-and-forget), so an onion delivery that can't complete yet (e.g. [dst]
  /// publishes no ad, or no relay circuit is available) does not throw here —
  /// the message simply stays undelivered (un-acked) and the outbox retries it
  /// until a circuit can be built. Failures surface as "not delivered", never
  /// as a silent clearnet leak.
  Future<void> send(NodeId dst, Uint8List payload, {bool anonymous = false});

  /// Like an anonymous [send], but attach a one-time reply block so the
  /// recipient can answer over THIS sender's already-built rendezvous circuit
  /// (the answer surfaces as a non-zero [InboundMessage.replyId]). Use for
  /// messages that expect a fast confirmation (e.g. a delivery ACK) — it costs
  /// the sender one extra reply-circuit build but saves the responder a full
  /// resolve + circuit-build, halving the perceived round-trip. Same no-clearnet
  /// -fallback + fire-and-forget semantics as [send]. Anonymity is unchanged:
  /// the reply block is the SAME one-shot onion-return mechanism, not a reused
  /// circuit, so messages stay mutually unlinkable.
  Future<void> sendWithReply(NodeId dst, Uint8List payload);

  /// Answer a message that carried a non-zero [InboundMessage.replyId], routing
  /// back over the sender's embedded one-time reply circuit (no DHT resolve, no
  /// fresh circuit, no public ad either side). [replyId] is TTL-bounded by the
  /// node; an expired one fails like any undeliverable anonymous send.
  Future<void> sendReply(int replyId, Uint8List payload);

  /// Inbound application payloads addressed to us.
  Stream<InboundMessage> messages();

  /// Live count of the node's active overlay sessions (its connected peers) —
  /// emits the current value and every change. Surfaced as the real peer count
  /// in the network UI (never a fabricated number).
  Stream<int> sessionCount();

  /// Point-in-time snapshot of the node's peer sessions (node_id, state,
  /// direction, transport). Empty for transports that don't track peers (the
  /// loopback fake). No timestamps — callers stamp "last seen" themselves.
  Future<List<PeerInfo>> peers();

  Future<void> dispose();
}

/// Optional source queue selection. The lane is local to this endpoint; it is
/// stripped before network encoding and grants no priority at relays.
/// An anonymous send retains [VeilTransport.send]'s onion-only contract.
abstract interface class LocalSourceTransport {
  Future<void> sendOnLocalLane(
    NodeId dst,
    Uint8List payload, {
    required int localLane,
    bool anonymous = false,
  });
}

/// Optional latency-critical datagram egress over an already-active direct
/// peer session at realtime priority.
///
/// Call signaling uses this surface so an answer/end frame cannot enter route
/// discovery or sit behind bulk, mailbox and media control work. Failure when
/// no direct session exists is expected: the caller keeps a durable fallback.
/// [anonymous] has exactly the same no-clearnet-fallback contract as
/// [VeilTransport.send]: an anonymous identity still sends only through the
/// onion rendezvous path.
abstract interface class RealtimeTransport {
  Future<void> sendRealtime(
    NodeId dst,
    Uint8List payload, {
    bool anonymous = false,
  });
}

/// Address an admitted physical session while keeping the receiving inbox
/// under the contact identity. These names can differ on sovereign devices.
/// Callers must supply their verified device route; anonymous sends use the
/// regular [RealtimeTransport] onion path instead.
abstract interface class DeviceRealtimeTransport {
  Future<void> sendRealtimeToDevice(
    NodeId identity,
    NodeId device,
    Uint8List payload,
  );
}

/// Optional non-anonymous low-latency egress through an already-connected
/// overlay relay. Unlike [RealtimeTransport], this does not require a direct
/// session to the destination and is suitable for cold call setup.
abstract interface class RelayRealtimeTransport {
  Future<void> sendRelayRealtime(NodeId dst, Uint8List payload);
}

/// A non-anonymous reliable send with a local queue and first-hop deadline.
/// Only for traffic the caller retries or replaces with a later update.
abstract interface class BoundedReliableTransport {
  static const maxPayloadBytes = 4096;

  Future<void> sendBoundedReliable(NodeId dst, Uint8List payload);
}

/// A bounded retry of an unacknowledged non-anonymous message. Prefer a
/// reliable relay that is independent of the direct route to [dst].
abstract interface class RelayRetryTransport {
  static const maxPayloadBytes = 4096;

  Future<void> sendRetryViaRelay(NodeId dst, Uint8List payload);
}

/// Optional latency-critical inbound control surface.
///
/// Production binds call control to a dedicated app endpoint. Keep that stream
/// separate from the ordinary inbox all the way into [MessagingService]: an
/// answer/end frame must not depend on an adapter-side merge controller or sit
/// behind chat/bulk delivery. Implementations without a dedicated endpoint do
/// not need to implement this interface.
abstract interface class RealtimeInboundTransport {
  Stream<InboundMessage> realtimeMessages();
}

/// A reliable, ordered, FLOW-CONTROLLED byte-stream to a peer — the transport's
/// windowed bulk channel (veil's SCTP-like stream: window-based flow control,
/// ordered delivery, retransmission). Unlike [VeilTransport.send] (fire-and-
/// forget datagrams with no congestion control), [write] back-pressures when the
/// peer's receive window is full, so a bulk file transfer rides the transport's
/// real congestion control instead of blasting + manual re-request. Mirrors
/// veil_flutter's `VeilStream`; an in-memory pipe implements it for tests.
abstract interface class ReliableStream {
  /// Write all of [data], resolving once the daemon has buffered it
  /// (flow-controlled). Throws if the stream is closed / the peer reset. The veil
  /// FFI caps one call at 16 MiB — callers chunk larger payloads.
  Future<void> write(Uint8List data);

  /// Read up to [maxBytes]. An EMPTY list means clean EOF (the peer closed its
  /// write half); further reads keep returning empty.
  Future<Uint8List> read({int maxBytes});

  /// Close + release the stream (idempotent).
  Future<void> close();

  /// Abort + release the stream (idempotent). Use when cancelling a timed-out
  /// transfer attempt so a blocked native read wakes promptly. A simple in-memory
  /// transport may implement this as [close].
  Future<void> abort();
}

/// Optional handshake state for transports whose open/write is optimistic.
/// False means the peer handshake is still pending, not a silent content server.
/// Throws on reset/closed handles. Queries must not block on network I/O.
abstract interface class ConnectionAwareReliableStream
    implements ReliableStream {
  bool get isConnected;
}

/// A transport whose receive window applies backpressure end to end when its
/// bounded application queue is full. It can safely accept a larger content
/// credit flight without relying on a fixed-size event queue.
abstract interface class NativeFlowControlledReliableStream
    implements ReliableStream {}

/// Optional local admission progress. Counts belong to this write and do not
/// imply peer receipt. Transport adapters keep the write's bytes contiguous.
abstract interface class ProgressiveReliableStream implements ReliableStream {
  Future<void> writeWithProgress(
    Uint8List data, {
    required void Function(int admittedBytes) onProgress,
  });
}

/// A [VeilTransport] that can also open/accept [ReliableStream]s — the bulk
/// file-transfer channel (any-size, flow-controlled). The production transport
/// implements it; simple datagram-only fakes need not, and the messaging layer
/// falls back to the datagram path when the transport is not a [StreamTransport].
abstract interface class StreamTransport {
  /// Open a reliable stream to [dst]'s chat endpoint (same routing/anonymity as
  /// a message), or null if one can't be opened.
  Future<ReliableStream?> openStream(NodeId dst);

  /// Accept the next inbound stream opened to our chat endpoint, or null on
  /// [timeout] (a server loop polls). The receive side of file streaming.
  ///
  /// A stream initiator is a sender too: [src] is the name it arrived under and
  /// [provenance] is what this device KNOWS about that name (audit X/V-01).
  /// This lane is the ANONYMOUS one — its peer is derived from an onion cell,
  /// so it is [SenderProvenance.claimed] by construction and by design. Read
  /// [provenance]; do not read [src] alone and assume.
  Future<({ReliableStream stream, NodeId src, SenderProvenance provenance})?>
  acceptStream({Duration timeout});

  /// Pre-warm the transport's outbound path toward [dst] so the next
  /// [openStream] / serve to that peer skips the cold-start (circuit-pool
  /// open) latency. Best-effort fire-and-forget; a no-op where the transport
  /// has no warmable state (in-memory test pipes).
  Future<void> warmStreamPeer(NodeId dst);
}

/// Optional direct P2P bulk stream surface.
///
/// Implementations expose this only when the native node can bridge AppOpen /
/// AppData directly over an active peer session. Callers must gate usage with
/// user P2P policy and anonymity posture; anonymous identities must never call
/// this surface.
abstract interface class P2PStreamTransport {
  Future<ReliableStream?> openP2PStream(NodeId dst);

  /// Same contract as [StreamTransport.acceptStream], with one difference that
  /// matters: this lane's initiator IS authenticated today (a remote APP_OPEN
  /// rides an OVL1 session; a local open is IPC), so [provenance] is normally
  /// [SenderProvenance.sessionPeer] or [SenderProvenance.localIpc] and a gate
  /// built on it costs nothing honest.
  Future<({ReliableStream stream, NodeId src, SenderProvenance provenance})?>
  acceptP2PStream({Duration timeout});
}
