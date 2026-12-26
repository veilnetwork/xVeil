import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:veil_flutter/veil_ffi.dart' show VeilHolePunchStatus;

import '../core/elapsed_clock.dart';
import '../core/ids.dart';
import '../core/log.dart';
import '../data/node/yggdrasil.dart';
import '../data/node/embedded_yggdrasil.dart';
import '../data/node/yggdrasil_contacts.dart';
import '../data/transport/bootstrap_invite.dart';
import '../data/transport/veil_flutter_transport.dart';
import 'group_service_providers.dart';
import 'yggdrasil_binding.dart';
import 'messaging.dart';
import 'p2p_policy_controller.dart';
import 'providers.dart';

/// The name to address [peer] by on the live leg.
///
/// A contact's live device wins, as before. Otherwise, on a LINKED device, a
/// send to MY OWN identity is a send to my master — a linked device does not
/// answer to the identity, the master does — so it goes to the master's device,
/// which the master itself announced. Null means "as addressed".
///
/// Pure so the rule can be pinned on its own: the wiring around it is a
/// provider, and this is the one decision in it.
NodeId? routeIncludingMaster({
  required NodeId peer,
  required NodeId? contactRoute,
  required NodeId? masterDevice,
  required NodeId? selfIdentity,
}) {
  if (contactRoute != null) return contactRoute;
  if (masterDevice == null || selfIdentity == null) return null;
  if (masterDevice == selfIdentity) return null;
  return peer == selfIdentity ? masterDevice : null;
}

/// Outcome of one explicit call-path hole-punch attempt as the endpoint
/// service consumes it: whether a direct session came up, plus a short,
/// address-free reason (structured stage name) for the transport badge/log
/// when it did not.
typedef P2PPunchResult = ({bool connected, String reason});

class _AutomaticEndpointShare {
  _AutomaticEndpointShare(this.uris, this.device);
  final List<String> uris;
  final String? device;
  DateTime? settledAt;
  late final Future<bool> sent;
}

/// P2P direct-session establishment, app side (real-P2P epic, layer 1+2).
///
/// The native admission gate (`veil_media_open_direct_channel` →
/// `peer_pnet_status().admitted`) honestly requires a live direct session —
/// this service builds the missing layer that ESTABLISHES one:
///
///  1. Mints this device's direct-dial endpoints — one `veil:bootstrap?...`
///     URI per private LAN address, carrying our pubkey+nonce and
///     `tcp://<ip>:<listenPort>` — and shares them with an ACCEPTED contact
///     over the existing E2E channel ([MessagingService.sendP2PEndpoints]).
///     Never published to DHT/ads; never sent when the local P2P policy
///     forbids that peer; nothing is shared while the node listener is
///     loopback-only ([lanListenEnabled] false — nobody could dial us).
///  2. On a contact's endpoints frame: re-checks the LOCAL policy (mutual
///     consent — transport admission only proved "accepted contact"), replies
///     with our endpoints (throttled), and dials theirs via the standard
///     bootstrap-join path. A successful dial in EITHER direction registers a
///     live session on both nodes, flipping `admitted` everywhere.
///  3. [ensureReady] is the call-time gate: kick an exchange + dial and poll
///     `admitted` inside a small budget so the transport negotiation can
///     honestly offer p2p when a direct session actually exists.
///
/// NAT traversal (hole punching) is the next layer; today a dial succeeds when
/// the peer is reachable (same LAN / public address).
class P2PEndpointService {
  P2PEndpointService(
    this._messaging, {
    required this._localAllowsP2P,
    required this._messagingAllowsP2P,
    required this._joinEndpoint,
    required this._pnetStatus,
    required this._myIdentity,
    Future<BootstrapInvite> Function()? myTransportIdentity,
    this.yggdrasilListener,
    this.embeddedYggdrasil,
    this.yggdrasilBinding,
    this.yggdrasilContacts,
    required this._listenPort,
    required this._listenScheme,
    required this._lanListenEnabled,
    Future<List<String>> Function()? localAddresses,
    Future<List<NodeId>> Function()? acceptedPeers,
    Future<List<NodeId>> Function()? ownDevices,
    Future<bool> Function(NodeId peer)? isOwnDevice,
    Future<NodeId> Function()? selfNode,
    this._listenTransports,
    this._attemptHolePunch,
    DateTime Function()? now,
    DateTime Function()? elapsedNow,
    Object? nodeBoot,
    // ignore: prefer_initializing_formals -- public parameter, private field.
  }) : _myTransportIdentity = myTransportIdentity,
       _localAddresses = localAddresses ?? _defaultLocalAddresses,
       _acceptedPeers = acceptedPeers ?? _noPeers,
       _ownDevices = ownDevices ?? _noPeers,
       _isOwnDevice = isOwnDevice ?? _notOwnDevice,
       // ignore: prefer_initializing_formals — public `selfNode:` → private field.
       _selfNode = selfNode,
       _automaticShares = nodeBoot == null ? {} : _sharesFor(nodeBoot),
       _now = now ?? DateTime.now,
       _elapsedNow = elapsedNow ?? _processElapsedNow;

  static Future<bool> _notOwnDevice(NodeId peer) async => false;

  static Future<List<NodeId>> _noPeers() async => const [];

  // Automatic shares survive provider reconstruction within the same node boot.
  // Use one elapsed origin for all such instances.
  static final _processElapsedNow = startElapsedClock();

  static final _sharesByBoot = Expando<Map<String, _AutomaticEndpointShare>>();

  static Map<String, _AutomaticEndpointShare> _sharesFor(Object boot) =>
      _sharesByBoot[boot] ??= {};

  // The UI can replace this service while the same node is coming online.
  // Boot announcements, automatic warm-ups and calls on an admitted route
  // can share the same mutual offer. A call lacking admission must try anew.
  final Map<String, _AutomaticEndpointShare> _automaticShares;
  static const _automaticShareWindow = Duration(seconds: 2);

  final MessagingService _messaging;
  final Future<bool> Function(NodeId peer) _localAllowsP2P;

  /// The per-contact opt-in that governs [warmForMessaging] — STRICTER than
  /// [_localAllowsP2P] and separate from it on purpose, so that relaxing the
  /// call-path policy cannot quietly hand every conversation a direct route.
  final Future<bool> Function(NodeId peer) _messagingAllowsP2P;

  /// Is this node a device of MY OWN identity document? Gates the re-keying
  /// of endpoint candidates whose wire source is the identity itself (mail
  /// between my devices is sealed AS the identity) — see [_onFrame].
  final Future<bool> Function(NodeId peer) _isOwnDevice;

  /// The RUNNING NODE's transport id. On the master it equals the identity;
  /// on a sibling it does not, and that difference is what lets [_onFrame]
  /// tell "my own echo" from "the master's candidates" — both present the
  /// shared identity key. Null falls back to the identity invite's id.
  final Future<NodeId> Function()? _selfNode;

  final Future<void> Function(String uri) _joinEndpoint;
  final Future<({bool admitted, bool hasCert})> Function(Uint8List peer)
  _pnetStatus;
  final BootstrapInvite Function() _myIdentity;

  /// The actual network key and PoW nonce. The shareable contact invite may
  /// instead name a sovereign authority with no transport key or nonce.
  final Future<BootstrapInvite> Function()? _myTransportIdentity;
  final YggdrasilListener? yggdrasilListener;
  final EmbeddedYggdrasil? embeddedYggdrasil;
  final Future<YggdrasilBinding?> Function()? yggdrasilBinding;
  final YggdrasilContacts? yggdrasilContacts;
  final int Function() _listenPort;
  final String Function() _listenScheme;
  final bool Function() _lanListenEnabled;

  /// Contacts to tell when our own address changes. Injected rather than read
  /// from storage here so the service stays a pure negotiator.
  final Future<List<NodeId>> Function() _acceptedPeers;

  /// My OWN other devices, which are not contacts and never appeared here.
  final Future<List<NodeId>> Function() _ownDevices;
  final Future<List<String>> Function() _localAddresses;

  /// Explicit call-path hole punch (real-P2P Stage B). Runs one bounded
  /// native attempt toward the peer and reports whether a direct session
  /// came up plus a short, address-free reason. Null when the running stack
  /// can't punch (loopback/dev transport) — the ladder then skips straight
  /// to relay. Injected so tests can drive the ladder with a mock.
  final Future<P2PPunchResult> Function(Uint8List peer)? _attemptHolePunch;

  /// Daemon listener-URI snapshot (null when the running stack can't provide
  /// one — loopback/dev transport). After the node's server-reflexive NAT
  /// probe the wildcard listener host is rewritten to the observed external
  /// IP, which is where the srflx endpoint candidate comes from (Stage B).
  final Future<List<String>> Function()? _listenTransports;
  final DateTime Function() _now;
  final DateTime Function() _elapsedNow;

  /// Newest endpoint URIs a peer shared with us (in-memory; endpoints are
  /// ephemeral runtime facts, not durable contact state).
  final Map<String, List<String>> _peerEndpoints = {};

  /// Newest applied timestamp for each identity and physical device.
  /// Out-of-order delivery cannot replace a newer address for the same key.
  final Map<String, int> _peerEndpointTs = {};

  // A sealed Nostr delivery identifies the sender but carries no native
  // srcDevice. Keep only the signed evidence for the current batch so a
  // later dial can check the live delegation again.
  final _delegatedOffers = <String, bool Function(YggdrasilBinding)>{};

  /// The device of a contact a live session actually terminates at.
  ///
  /// A PLAIN MAP, refreshed by the ladder, because [routeFor] is read on the
  /// egress path of every message, ack and receipt — where the service's own
  /// rule already stands: a policy read hits storage and an admission check
  /// crosses the FFI, and neither belongs there.
  ///
  /// Why a device rather than the identity: `admitted(identity)` answers
  /// "SOME session exists to some device of this identity", so a dead
  /// device's entry keeps answering yes — measured on the stand 2026-09-22,
  /// with the device holding the session killed, both ends still reported
  /// admitted and nothing was delivered for 231 s. `admitted(device)` matches
  /// the session's own `node_id`, which is the device, and is therefore the
  /// precise question.
  final Map<String, NodeId> _liveDevice = {};

  /// Which devices a CONTACT has told us about, keyed by that contact's
  /// identity.
  ///
  /// A contact's endpoints used to live in one slot per identity, so the
  /// second device of a two-device peer overwrote the first — and the
  /// staleness guard then threw the older share away for good. Measured on
  /// the stand 2026-09-22: with the device that held the session killed and
  /// the mailbox drain paused, nothing reached the surviving device in 202 s,
  /// because this node held no address for it at all.
  ///
  /// Every share already declares its sender's device (`d` on the wire), so
  /// this costs no new format — only the decision to keep what arrives
  /// instead of overwriting it.
  final Map<String, Map<String, NodeId>> _contactDevices = {};

  /// The verified device that owns a contact's latest transport-key offer.
  /// The identity lookup still exposes those addresses, while dialing uses
  /// the device's one lane for both unsolicited shares and call warm-ups.
  final Map<String, NodeId> _contactEndpointOwner = {};

  /// Last time we SENT our endpoints to a peer (reply throttle).
  final Map<String, DateTime> _lastSharedAt = {};
  final _sharing = <String>{};
  final _admissionInFlight =
      <String, Future<({bool admitted, bool hasCert})>>{};
  final _punchInFlight = <String, Future<P2PPunchResult>>{};
  int _lastEndpointTimestamp = 0;

  /// Last time we asked whether the device we are ADDRESSING still holds a
  /// session. Its own clock, far shorter than the warm throttle, because the
  /// two answer different questions: the warm throttle paces an expensive
  /// ladder, this paces one admission lookup.
  final Map<String, DateTime> _lastRouteCheckAt = {};

  /// Per-peer dial ownership and notification of a changed address list.
  final Map<String, Completer<void>> _dialing = {};
  // A reconnect cannot replace a native join in flight. Retain at most the
  // latest return for each provisioned device until the dial lane is free.
  final _pendingMeshReturns = <String, ({NodeId owner, String target})>{};
  var _meshChanged = Completer<void>();

  void _rememberPeerEndpoints(String key, List<String> uris) {
    if (listEquals(_peerEndpoints[key], uris)) return;
    _pendingMeshReturns.remove(key);
    _peerEndpoints[key] = List.unmodifiable(uris);
    _admissionInFlight.remove(key);
    final active = _dialing[key];
    if (active != null && !active.isCompleted) active.complete();
  }

  /// Re-decide which of [peer]'s devices to address, off the hot path.
  ///
  /// Runs where an admission check already runs — behind the ladder's own
  /// throttle — so the egress path stays a map lookup. A device that stops
  /// answering is FORGOTTEN here rather than left standing: keeping a stale
  /// choice is precisely the failure this exists to end, and falling back to
  /// the identity is what the app did before any of this.
  Future<NodeId?> _refreshRoute(NodeId peer) async {
    final devices = _contactDevices[peer.hex]?.values.toList(growable: false);
    if (devices == null || devices.isEmpty) return null;
    final previous = routeFor(peer);
    var previousUnconfirmed = false;
    for (final device in devices) {
      if (_disposed) return null;
      final live = await _observeAdmission(device);
      if (_disposed || routeFor(peer) != previous) return null;
      if (_retiredDevices.contains(device.hex)) continue;
      if (live == null && device == previous) previousUnconfirmed = true;
      if (live == true) {
        _liveDevice[peer.hex] = device;
        if (previous != device) {
          devLog(
            () =>
                'xVeil[p2p]: addressing ${peer.short} as device '
                '${device.short}',
          );
        }
        return previous == device ? null : device;
      }
    }
    if (!previousUnconfirmed && _liveDevice.remove(peer.hex) != null) {
      // A ROUTE THAT JUST DISAPPEARED IS THE ONE MOMENT THE LADDER IS WORTH
      // RE-RUNNING, and the throttle is what stops it.
      //
      // The throttle exists to keep a busy conversation from re-dialling on
      // every ack and receipt, and for a peer whose route is steady that is
      // exactly right. A route that has gone is the opposite case: the frames
      // being written now have nowhere to go, and waiting out the remainder of
      // a two-minute window before even trying is a delay bought for nothing.
      // Measured on the stand 2026-09-22: with the device holding the session
      // killed, the switch to the surviving one took 115 s — about one whole
      // throttle period.
      //
      // It cannot spin. This branch fires only on the transition from "some
      // device held a session" to "none", and the entry is gone afterwards, so
      // a peer that is simply offline earns one extra ladder run, not a loop.
      _lastWarmAt.remove(peer.hex);
      devLog(
        () =>
            'xVeil[p2p]: no device of ${peer.short} holds a session — back to '
            'the identity, and the next frame may re-run the ladder',
      );
    }
    return null;
  }

  Future<bool> _refreshMessagingRoute(
    NodeId peer, {
    bool sessionOpened = false,
  }) async {
    final changedTo = await _refreshRoute(peer);
    if (changedTo == null && !sessionOpened) return false;
    final route = changedTo ?? routeFor(peer);
    try {
      if (!_disposed &&
          await _messagingAllowsP2P(
            peer,
          ).timeout(_endpointReadDeadline, onTimeout: () => false) &&
          !_disposed &&
          routeFor(peer) == route) {
        onDirectSessionUp?.call(peer);
      }
    } catch (error) {
      devLog(() => 'xVeil[p2p]: route notification failed: $error');
    }
    return changedTo != null;
  }

  /// The name to ADDRESS [peer] by, when a live session names one.
  ///
  /// Null means "as before": the identity the caller already holds. A
  /// certificate is published under the identity either way — the daemon
  /// resolves it from the session's own proof — so this changes the route a
  /// frame takes and nothing about how it is sealed.
  NodeId? routeFor(NodeId peer) => _liveDevice[peer.hex];

  /// Told when a messaging route is acquired or moves to another device.
  ///
  /// The ladder is fire-and-forget by design — a chat must not wait on it — so
  /// the frame that triggered a warm goes out the old way and only the NEXT
  /// one was meant to benefit. That left the queue behind: the live-resend
  /// ladder starts at 20 s and doubles, and bringing a session up was measured
  /// at about fifty seconds, so frames already queued sat out minutes of
  /// backoff while a working direct route stood idle beside them.
  ///
  /// Wired to the messaging service's rewind, which it already performs when
  /// authenticated inbound proves a peer alive. A session coming up is the
  /// same news, earlier.
  void Function(NodeId peer)? onDirectSessionUp;

  /// Short, address-free reason the last [ensureReady] ladder fell back to
  /// relay for a peer (structured hole-punch outcome / stage name). Read by
  /// the transport-badge/log layer; cleared when a direct session comes up.
  final Map<String, String> _fallbackReason = {};

  /// Last time the MESSAGING warm ran the ladder for a peer. Separate from
  /// [_lastSharedAt]: that throttles one frame, this throttles the whole
  /// ladder, which reshares, dials and punches.
  final Map<String, DateTime> _lastWarmAt = {};
  final _warming = <String>{};
  final _lastDeniedWarmAt = <String, DateTime>{};

  void Function(NodeId, String)? _handler;
  bool _started = false;

  /// This service belonged to ONE identity's messaging pipeline, and the
  /// provider replaces it on a switch. Detaching the inbound handler was all
  /// [dispose] did, so everything else went on: the ladder, the announce, the
  /// share. Both halves of that are wrong.
  ///
  /// The frames go out on the `_messaging` captured at construction — A's
  /// pipeline — while `_localAllowsP2P` is a closure over the provider, which
  /// answers with whoever is ACTIVE. So after an all-online switch, B's P2P
  /// policy authorised sharing and dialling A's direct endpoints on A's
  /// pipeline: a decision one identity made, applied to another's address
  /// (report18 XV18-M6). Sharing an endpoint is handing over a real network
  /// address, which is the thing "only nodes I add myself" exists to withhold.
  ///
  /// Checked at every entry point AND after the awaits inside them: a share
  /// that has already passed the policy check but not yet reached
  /// `sendP2PEndpoints` is exactly the case a flag set at the top would miss.
  bool _disposed = false;

  static const _shareThrottle = Duration(minutes: 3);

  /// How often a conversation may re-run the ladder toward one peer. A chat
  /// sends many frames — acks, receipts, typing — through the same egress, and
  /// the ladder is expensive on both ends. Shorter than [_shareThrottle]
  /// because a warm that finds nothing should get another go within the life of
  /// a conversation, not three minutes later.
  static const _warmThrottle = Duration(minutes: 2);

  /// How often to ask whether the device we are currently addressing still
  /// holds a session.
  ///
  /// Much shorter than [_warmThrottle] because it buys something different and
  /// costs far less: one admission lookup against ONE device, not a ladder on
  /// both ends. It is what stops a route that has died from staying in use for
  /// the remainder of a warm window — measured on the stand as a 115-second
  /// switch to a peer's surviving device, about one whole warm period.
  ///
  /// Only paid while a route exists. A peer addressed by its identity — every
  /// peer, before any of this — never reaches the lookup.
  static const _routeCheckThrottle = Duration(seconds: 20);
  static const _maxEndpointsPerFrame = 4;
  static const _admissionDeadline = Duration(milliseconds: 700);
  static const _endpointReadDeadline = Duration(seconds: 3);
  static const _shareDeadline = Duration(seconds: 8);
  static const _deniedWarmThrottle = Duration(seconds: 2);

  /// Host/LAN-dial slice of the call-time ladder: how long to poll for the
  /// cheap same-network dial to admit a session before escalating to the
  /// explicit hole punch. Kept short so the punch (up to its own ~5 s daemon
  /// budget) still fits inside the call FSM's signaling window.
  static const _hostDialWindow = Duration(milliseconds: 1500);

  StreamSubscription<bool>? _meshLink;

  // Signed local removals are final for a device key. A membership read
  // already in flight must not restore an address after the removal.
  final _retiredDevices = <String>{};

  // Admission, address discovery and earlier dials may outlive consent.
  // Recheck the owner of the offer immediately before each network action.
  Future<bool> _allowsAttempt(NodeId owner, {required bool messaging}) async {
    bool current() => !_disposed && !_retiredDevices.contains(owner.hex);
    try {
      if (!current() ||
          !await _localAllowsP2P(owner).timeout(_endpointReadDeadline) ||
          !current()) {
        return false;
      }
      if (messaging &&
          !await _messagingAllowsP2P(owner).timeout(_endpointReadDeadline)) {
        return false;
      }
      return current();
    } catch (_) {
      return false;
    }
  }

  void start() {
    if (_started) return;
    _started = true;
    _handler = _onFrame;
    _messaging.onP2PEndpoints = _handler;
    _messaging.onOwnDeviceEndpoints = (device, body) =>
        _onFrame(device, body, requireDeviceProof: true);
    _messaging.onOwnDeviceRevoked = (device) async {
      _retiredDevices.add(device.hex);
      _rememberPeerEndpoints(device.hex, const []);
      _delegatedOffers.remove(device.hex);
      _liveDevice.removeWhere((_, value) => value == device);
      await embeddedYggdrasil?.revokeDevice(device);
    };
    final mesh = embeddedYggdrasil;
    if (mesh != null) {
      _messaging.onP2PPolicyChanged = (peer) =>
          mesh.recheck(_localAllowsP2P, peer: peer);
      unawaited(mesh.recheck(_localAllowsP2P));
      // Advertise once on late boot. On subsequent returns wake only the
      // existing connector for each still-authorized outbound adapter.
      var announced = mesh.listener.canAdvertise;
      _meshLink = mesh.connectivity.listen((connected) {
        _meshChanged.complete();
        _meshChanged = Completer<void>();
        _pendingMeshReturns.clear();
        if (!connected || _disposed || !mesh.listener.canAdvertise) return;
        if (!announced) {
          announced = true;
          unawaited(announceLocalEndpoints());
          return;
        }
        for (final route in mesh.outboundRoutes) {
          // A pending admission reply describes the previous uplink, even
          // when the device still advertises exactly the same mesh address.
          _admissionInFlight.remove(route.device.hex);
          unawaited(_resumeMesh(route.device, route.owner, route.target));
        }
      });
    }
  }

  Future<void> _resumeMesh(NodeId device, NodeId owner, String target) async {
    try {
      // Automatic recovery needs messaging consent even if a call was
      // previously allowed to use the same address.
      final revision = _meshChanged;
      if (_disposed || !_lanListenEnabled()) return;
      if (!await _allowsAttempt(owner, messaging: true) ||
          revision.isCompleted ||
          _disposed ||
          !_lanListenEnabled() ||
          _retiredDevices.contains(device.hex) ||
          yggdrasilListener?.canAdvertise != true ||
          !embeddedYggdrasil!.outboundRoutes.contains(
            (device: device, owner: owner, target: target),
          )) {
        return;
      }
      final uri = _peerEndpoints[device.hex]?.where((uri) {
        if (!YggdrasilBinding.isAddress(uri)) return false;
        final invite = BootstrapInvite.parse(uri);
        return invite.transport == target && invite.nodeId == device;
      }).singleOrNull;
      if (uri == null) return;
      if (_dialing.containsKey(device.hex)) {
        _pendingMeshReturns[device.hex] = (owner: owner, target: target);
        return;
      }
      await _dialPeer(
        device,
        presentsIdentity: device == owner ? null : owner,
        resumeMesh: uri,
        messaging: true,
      );
    } catch (_) {
      // The daemon's ordinary retry loop remains available.
    }
  }

  void dispose() {
    _disposed = true;
    _pendingMeshReturns.clear();
    unawaited(_meshLink?.cancel());
    if (_messaging.onP2PEndpoints == _handler) {
      _messaging.onP2PEndpoints = null;
      _messaging.onOwnDeviceEndpoints = null;
      _messaging.onOwnDeviceRevoked = null;
      if (embeddedYggdrasil != null) _messaging.onP2PPolicyChanged = null;
    }
  }

  /// Peer endpoints currently known (diagnostics/debug hook).
  List<String> knownEndpoints(NodeId peer) =>
      List.unmodifiable(_peerEndpoints[peer.hex] ?? const []);

  /// Why the last call-time [ensureReady] for [peer] settled on relay, as a
  /// short address-free phrase (structured hole-punch outcome / stage), or
  /// null when the direct route is up / was never attempted. Fed into the
  /// transport-badge/log layer; never carries peer addresses.
  String? lastFallbackReason(NodeId peer) => _fallbackReason[peer.hex];

  /// Share our direct endpoints with [peer] if policy + posture allow.
  /// Throttled per peer unless [force]. When [requestReshare] is set the
  /// frame asks the receiver to reply with FRESH endpoints even inside its
  /// own throttle window — call-time exchange must be mutual (a one-sided
  /// exchange, the receiver's throttled non-reply, was the Stage B bug).
  Future<void> maybeShare(
    NodeId peer, {
    bool force = false,
    bool requestReshare = false,
  }) async {
    if (!force && !_sharing.add(peer.hex)) return;
    try {
      await _shareEndpoints(peer, force: force, requestReshare: requestReshare);
    } catch (error) {
      devLog(() => 'xVeil[p2p]: endpoint share failed: $error');
    } finally {
      if (!force) _sharing.remove(peer.hex);
    }
  }

  int _nextEndpointTimestamp(DateTime now) {
    final wall = now.millisecondsSinceEpoch;
    return _lastEndpointTimestamp = wall > _lastEndpointTimestamp
        ? wall
        : _lastEndpointTimestamp + 1;
  }

  Future<void> _shareEndpoints(
    NodeId peer, {
    required bool force,
    required bool requestReshare,
    bool coalesceAutomatic = false,
    bool messaging = false,
    Future<List<String>> Function()? mint,
    int? mintedAt,
  }) async {
    if (_disposed) return;
    if (!_lanListenEnabled()) return; // loopback bind — nothing dialable
    if (!await _localAllowsP2P(
      peer,
    ).timeout(_endpointReadDeadline, onTimeout: () => false)) {
      return;
    }
    final at = _lastSharedAt[peer.hex];
    final now = _elapsedNow();
    if (!force && at != null && now.difference(at) < _shareThrottle) return;
    // Order overlapping mints by when they started, including two starts
    // in the same millisecond.
    final ts = mintedAt ?? _nextEndpointTimestamp(_now());
    var uris = await (mint ?? _mintLocalUris)();
    if (uris.isEmpty) return;
    // AGAIN, after the mint. The policy answer above may already belong to
    // the identity that replaced ours.
    if (_disposed) return;
    // WHICH DEVICE THIS IS. Mail between my own devices is sealed AS the
    // identity, and both devices publish under the identity's key, so nothing
    // else in this frame can tell one sibling from another: the wire source is
    // the shared identity and so is the key every candidate presents. The
    // receiver therefore filed a sibling's addresses under the identity, while
    // the device group dials a sibling by its DEVICE id — which consequently
    // had no endpoints at all, and every byte between a person's own devices
    // took the mailbox.
    //
    // Measured on the stand (2026-09-21): `knownPeerEndpoints: 0` for the
    // sibling's device id and 2 for the identity, in both directions, with the
    // live leg never arriving and the mirror landing 85 seconds later out of a
    // relay. Both devices on one machine.
    //
    // Only useful between my own devices, and only read there — an ordinary
    // contact is dialed by the identity it presents, which is what we want.
    // Absent from an older build's frame, and the receiver falls back to what
    // it did before.
    String? myDevice;
    try {
      myDevice = (await _selfNode?.call().timeout(_endpointReadDeadline))?.hex;
    } catch (_) {
      myDevice = null;
    }
    if (_disposed) return;
    Map<String, String>? proof;
    if (yggdrasilListener != null && uris.any(YggdrasilBinding.isAddress)) {
      try {
        final binding = await yggdrasilBinding?.call().timeout(
          _endpointReadDeadline,
        );
        if (_disposed) return;
        if (myDevice != null) {
          proof = binding?.sign(peer, myDevice, ts, uris, requestReshare);
        }
      } catch (_) {
        // Preserve LAN and public candidates when signing is unavailable.
      }
      if (proof == null || !await yggdrasilListener!.hasLocalAddress()) {
        proof = null;
        uris = uris.where((u) => !YggdrasilBinding.isAddress(u)).toList();
        if (uris.isEmpty) return;
      }
    }
    final body = jsonEncode({
      'y': ?proof,
      'v': 1,
      'ts': ts,
      'e': uris,
      if (requestReshare) 'r': 1,
      'd': ?myDevice,
    });
    void markShared() {
      if (!_disposed && _lastSharedAt[peer.hex]?.isAfter(now) != true) {
        _lastSharedAt[peer.hex] = now;
      }
    }

    Future<bool> send() async {
      if (!await _allowsAttempt(peer, messaging: messaging) ||
          _disposed ||
          !_lanListenEnabled() ||
          (proof != null && !yggdrasilListener!.canAdvertise)) {
        return false;
      }
      return _messaging
          .sendP2PEndpoints(peer, body, sentAtMs: ts)
          .timeout(_shareDeadline, onTimeout: () => false);
    }

    if (!requestReshare) {
      if (await send()) markShared();
      return;
    }
    while (!_disposed) {
      final startedAt = _elapsedNow();
      _automaticShares.removeWhere(
        (_, share) =>
            share.settledAt != null &&
            startedAt.difference(share.settledAt!).abs() >
                _automaticShareWindow,
      );
      final previous = _automaticShares[peer.hex];
      // A cold call must send even after a recent warm-up. Once admitted,
      // it can reuse that new request during the answer handshake.
      if (!coalesceAutomatic ||
          previous == null ||
          previous.device != myDevice ||
          !listEquals(previous.uris, uris)) {
        final share = _AutomaticEndpointShare(uris, myDevice);
        share.sent = Future.sync(send).whenComplete(() {
          share.settledAt = _elapsedNow();
        });
        _automaticShares[peer.hex] = share;
        if (await share.sent) markShared();
        return;
      }
      try {
        if (await previous.sent.timeout(
          _shareDeadline,
          onTimeout: () => false,
        )) {
          markShared();
          return;
        }
      } catch (_) {
        // The original announcer reports its error. This instance can retry.
      }
      if (identical(_automaticShares[peer.hex]?.sent, previous.sent)) {
        _automaticShares.remove(peer.hex);
      }
    }
  }

  /// Tell every accepted contact where to find us, because we just moved.
  ///
  /// A node reboot — the anonymity switch, an identity change, a routing change
  /// — does not come back on the same port: `_teardownRealStack` alternates the
  /// listen offset deliberately, so the next boot never rebinds a port still in
  /// lingering teardown. Every peer's cached endpoint for us is therefore wrong
  /// the moment we come back, and nothing used to say so. They found out only
  /// when something else happened to run the ladder, and until then a direct
  /// route could not be dialed in either direction.
  ///
  /// Nothing else fills this gap. [warmForMessaging] returns early when
  /// [_admitted] is true, and admitted means "some live session exists" — which
  /// it does, over the relay — so the conversation path never reshares. The
  /// call path does force a reshare, but only once a call is already being
  /// placed, which is exactly when there is no time left to recover.
  ///
  /// Forced past the share throttle, since the address really did change.
  /// [requestReshare] because the peer's own view is symmetric: it wants ours,
  /// we want its. [max] bounds the boot burst on a large roster; the rest keep
  /// the ordinary path (a share on their next ladder run).
  Future<void> announceLocalEndpoints({int max = 32}) async {
    if (_disposed) return;
    if (!_lanListenEnabled()) return; // loopback bind — nothing dialable
    // Own devices and contacts are independent rosters. Prefer the former
    // within the bounded burst, even when the contact lookup is unavailable.
    Future<List<NodeId>> read(
      Future<List<NodeId>> Function() lookup,
      String label,
    ) async {
      try {
        return await lookup().timeout(_endpointReadDeadline);
      } catch (error) {
        devLog(() => 'xVeil[p2p]: could not list $label: $error');
        return const [];
      }
    }

    final lists = await Future.wait([
      read(_ownDevices, 'own devices'),
      read(_acceptedPeers, 'contacts'),
    ]);
    final peers = <NodeId>[];
    final seen = <String>{};
    for (final list in lists) {
      for (final peer in list) {
        if (seen.add(peer.hex)) peers.add(peer);
      }
    }
    if (peers.isEmpty) return;
    devLog(
      () =>
          'xVeil[p2p]: announcing our endpoints to '
          '${peers.length > max ? max : peers.length} peer(s) after node boot',
    );
    final targets = peers.take(max).toList(growable: false);
    Future<List<String>>? snapshot;
    // All peers receive the same generation of this snapshot. A slow worker
    // must not label old addresses newer than a subsequent call-time mint.
    final mintedAt = _nextEndpointTimestamp(_now());
    Future<void> announce(NodeId peer) async {
      if (_disposed) return;
      try {
        await _shareEndpoints(
          peer,
          force: true,
          requestReshare: true,
          coalesceAutomatic: true,
          mint: () => snapshot ??= _mintLocalUris(),
          mintedAt: mintedAt,
        );
      } catch (error) {
        devLog(() => 'xVeil[p2p]: announce to ${peer.short} failed: $error');
      }
    }

    // A slow contact may occupy one worker, but must not prevent other
    // contacts from getting their new route. Keep startup fanout bounded.
    const parallel = 4;
    var next = 0;
    Future<void> worker() async {
      while (next < targets.length && !_disposed) {
        await announce(targets[next++]);
      }
    }

    await Future.wait([for (var i = 0; i < parallel; i++) worker()]);
  }

  /// Reopen only the imported address for this pending greeting. Do not
  /// broadcast endpoints or start the general discovery ladder on cold boot.
  Future<bool> restorePendingRequest(
    NodeId peer,
    String requestId,
    bool Function() current,
  ) async {
    final cache = yggdrasilContacts;
    bool active() =>
        !_disposed &&
        current() &&
        _lanListenEnabled() &&
        yggdrasilListener?.canAdvertise == true;
    if (cache == null || !active()) return false;
    Future<BootstrapInvite?> permitted() async {
      if (!active() ||
          !await _localAllowsP2P(peer) ||
          !active() ||
          !await _messagingAllowsP2P(peer) ||
          !active()) {
        return null;
      }
      return cache.pendingRequest(peer, _now(), requestId: requestId);
    }

    try {
      final hint = await permitted();
      if (hint == null || !active()) return false;
      if (!await _admitted(peer)) {
        if (!active() || _warming.contains(peer.hex)) return false;
        if (!await yggdrasilListener!.hasLocalAddress()) return false;
        final latest = await permitted();
        if (!active() || latest?.toUri() != hint.toUri()) return false;
        await _joinUnlessListening(hint);
        for (var i = 0; i < 10 && active(); i++) {
          if (await _admitted(peer)) break;
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
      }
      final confirmed = await permitted();
      return confirmed?.toUri() == hint.toUri() &&
          active() &&
          await _admitted(peer) &&
          active();
    } catch (_) {
      return false;
    }
  }

  /// Messaging entry to the ladder — the reason a conversation can ever get a
  /// direct route at all. [ensureReady] is the CALL path: it must answer now,
  /// so the caller waits on it. A chat must not wait on anything, so this is
  /// fire-and-forget and returns nothing: the message it rode in on still goes
  /// out the way it always did, and it is the NEXT one that benefits.
  ///
  /// Order matters. The throttle is checked first and in memory, so the steady
  /// state of a busy conversation is one map lookup per frame — the policy read
  /// hits storage and [_admitted] crosses the FFI, and neither belongs on the
  /// path of every ack and receipt.
  ///
  /// [messagingAllowsP2P] is the per-contact opt-in, NOT the global policy the
  /// call path uses. See `p2pMessagingAllows`.
  Future<void> warmForMessaging(NodeId peer) async {
    if (_disposed) return;
    if (!_lanListenEnabled()) return; // loopback bind — nothing dialable
    final now = _elapsedNow();
    // IS THE DEVICE WE ARE ADDRESSING STILL THERE? Asked BEFORE the warm
    // throttle, because the throttle is precisely what hides the answer.
    //
    // Everything below this is governed by a two-minute window meant to pace a
    // ladder. Route staleness is not that question: while the window runs, every
    // frame is addressed to a device that has gone, and the first thing that
    // could notice is the warm this throttle is about to refuse. That is the
    // 115-second switch measured on the stand.
    //
    // One admission lookup against one device, at most every twenty seconds,
    // and only for a peer that HAS a route. [_refreshRoute] does the rest: it
    // picks a surviving device if there is one, and otherwise forgets the route
    // and rewinds the warm throttle so the ladder may run now.
    final routed = _liveDevice[peer.hex];
    if (routed != null) {
      final checked = _lastRouteCheckAt[peer.hex];
      if (checked == null || now.difference(checked) >= _routeCheckThrottle) {
        _lastRouteCheckAt[peer.hex] = now;
        final live = await _observeAdmission(routed);
        if (_disposed) return;
        // A failed observation leaves the previous route intact.
        if (live == null) return;
        if (!live && await _refreshMessagingRoute(peer)) return;
        if (_disposed) return;
      }
    }
    final last = _lastWarmAt[peer.hex];
    if (last != null && now.difference(last) < _warmThrottle) return;
    final denied = _lastDeniedWarmAt[peer.hex];
    if (denied != null && now.difference(denied) < _deniedWarmThrottle) return;
    if (!_warming.add(peer.hex)) return;
    try {
      if (!await _messagingAllowsP2P(
        peer,
      ).timeout(_endpointReadDeadline, onTimeout: () => false)) {
        _lastDeniedWarmAt[peer.hex] = _elapsedNow();
        return;
      }
      if (_disposed) return;
      _lastDeniedWarmAt.remove(peer.hex);
      // Only an allowed attempt consumes the long retry throttle.
      _lastWarmAt[peer.hex] = now;
      // Already direct — nothing to warm, and re-running the ladder here would
      // reshare endpoints on a schedule the peer never asked for. The ROUTE
      // is still re-decided: a peer with a session is exactly the case where
      // which of its devices holds one can have changed under us, and doing
      // it only on the ladder's success path left that answer to go stale for
      // as long as the session lasted.
      if (await _admitted(peer)) {
        await _refreshMessagingRoute(peer);
        return;
      }
      devLog(
        () =>
            'xVeil[p2p]: messaging warm — running the ladder for '
            '${peer.short}',
      );
      final ok = await _ensureReady(peer, automatic: true);
      devLog(
        () =>
            'xVeil[p2p]: messaging warm for ${peer.short} '
            '${ok ? "got a direct session" : "stayed on the relay path"}',
      );
      // The outbox can start retrying as soon as the callback fires. Publish
      // the admitted device first so those attempts use the recovered route.
      await _refreshMessagingRoute(peer, sessionOpened: ok);
    } catch (e) {
      // Best-effort by construction: the conversation is already delivering
      // over the mailbox, and a warm that throws must not touch that.
      devLog(() => 'xVeil[p2p]: messaging warm for ${peer.short} failed: $e');
    } finally {
      _warming.remove(peer.hex);
    }
  }

  /// Call-time gate: make "peer reachable for P2P" mean "a live direct session
  /// exists (or came up within the ladder)". Strict ladder, escalating only
  /// when the cheaper rung fails, matching the Stage B design order:
  ///
  ///   existing admitted → host/LAN dial → explicit hole punch → relay.
  ///
  /// Call-time exchange bypasses the 3-minute share throttle on BOTH sides
  /// (forced reshare + reshare-request flag), so the peer always has fresh
  /// endpoints to dial back. A relay fallback records a short, address-free
  /// reason ([lastFallbackReason]); a side-effect punch keeps running
  /// daemon-side even past [budget], warming the direct route for the next
  /// attempt. Anonymity never reaches here — [_localAllowsP2P] denies P2P
  /// for an anonymous local identity, and the daemon refuses a punch under
  /// an onion-service posture regardless.
  Future<bool> ensureReady(
    NodeId peer, {
    Duration budget = const Duration(milliseconds: 2500),
  }) => _ensureReady(peer, budget: budget);

  Future<bool> _ensureReady(
    NodeId peer, {
    Duration budget = const Duration(milliseconds: 2500),
    bool automatic = false,
  }) async {
    if (_disposed) return false;
    if (!await _localAllowsP2P(
      peer,
    ).timeout(_endpointReadDeadline, onTimeout: () => false)) {
      return false;
    }
    if (_disposed) return false;

    Future<void> share({bool admitted = false}) =>
        _shareEndpoints(
          peer,
          force: true,
          requestReshare: true,
          coalesceAutomatic: automatic || admitted,
          messaging: automatic,
        ).catchError((Object error) {
          devLog(() => 'xVeil[p2p]: endpoint preparation failed: $error');
        });

    // An existing physical-device route satisfies an automatic warm-up.
    // At call time, refresh the peer's endpoints for its side of the ladder.
    if (await _contactAdmitted(peer)) {
      _fallbackReason.remove(peer.hex);
      if (!automatic) unawaited(share(admitted: true));
      return true;
    }

    // Force a mutual, throttle-bypassing endpoint exchange before dialing:
    // both sides must reshare fresh endpoints at call time.
    unawaited(share());
    // A known endpoint or an admitted session can make progress while the
    // advertisement is being persisted and sent to the peer.

    // Rung 2 — host/LAN dial: redeem the peer's shared endpoints (also
    // REGISTERS the peer with the daemon, a precondition for the punch) and
    // give the cheap same-network route a short window to admit.
    if (yggdrasilListener?.canAdvertise == true &&
        yggdrasilContacts != null &&
        _lanListenEnabled() &&
        !_peerEndpoints.containsKey(peer.hex)) {
      final saved = await yggdrasilContacts!
          .lookup(peer, _now())
          .timeout(_endpointReadDeadline, onTimeout: () => null);
      if (_disposed) return false;
      final request = automatic && saved == null
          ? await yggdrasilContacts!
                .pendingRequest(peer, _now())
                .timeout(_endpointReadDeadline, onTimeout: () => null)
          : null;
      if (_disposed) return false;
      if ((saved != null || request != null) &&
          await yggdrasilListener!.hasLocalAddress()) {
        if (!await _localAllowsP2P(
              peer,
            ).timeout(_endpointReadDeadline, onTimeout: () => false) ||
            _disposed) {
          return false;
        }
        if (automatic &&
            (!await _messagingAllowsP2P(
                  peer,
                ).timeout(_endpointReadDeadline, onTimeout: () => false) ||
                _disposed)) {
          return false;
        }
        if (saved == null) {
          // Recheck the pending request after policy I/O. Never promote this
          // one-request hint into the general endpoint lists or use it for calls.
          final current = await yggdrasilContacts!
              .pendingRequest(peer, _now())
              .timeout(_endpointReadDeadline, onTimeout: () => null);
          if (_disposed) return false;
          if (current != null &&
              current.toUri() == request?.toUri() &&
              yggdrasilListener?.canAdvertise == true &&
              !_peerEndpoints.containsKey(peer.hex) &&
              _lanListenEnabled()) {
            unawaited(_joinUnlessListening(current).catchError((Object _) {}));
          }
        } else {
          final owner = saved.nodeId;
          // A live offer wins over an in-flight read. Device ownership must
          // still be verifiable after restart, even for an encrypted record.
          if (!_peerEndpoints.containsKey(peer.hex) &&
              (owner == peer ||
                  (_messaging.deviceProofAllowed(peer, owner) &&
                      !_peerEndpoints.containsKey(owner.hex)))) {
            _rememberPeerEndpoints(peer.hex, [saved.toUri()]);
            if (owner != peer) {
              _contactEndpointOwner[peer.hex] = owner;
              (_contactDevices[peer.hex] ??= {})[owner.hex] = owner;
              _rememberPeerEndpoints(owner.hex, [saved.toUri()]);
            }
          }
        }
      }
    }
    final endpointOwner = _contactEndpointOwner[peer.hex];
    unawaited(
      _dialPeer(
        endpointOwner ?? peer,
        presentsIdentity: endpointOwner == null ? null : peer,
        messaging: automatic,
      ),
    );
    // Real elapsed time, not the injectable wall clock: the poll is bounded
    // by actual delays, and a frozen test clock must not turn it into an
    // infinite loop.
    final hostSw = Stopwatch()..start();
    final hostWindow = budget < _hostDialWindow ? budget : _hostDialWindow;
    while (hostSw.elapsed < hostWindow) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      if (_disposed) return false;
      if (await _contactAdmitted(peer)) {
        _fallbackReason.remove(peer.hex);
        return true;
      }
    }

    // Rung 3 — explicit hole punch, BEFORE relay. Skipped only when the stack
    // can't punch (loopback/dev). The native attempt is bounded and single-
    // flight daemon-side; on success `admitted` flips the standard way.
    final punch = _attemptHolePunch;
    if (punch != null) {
      // NAT admission is keyed by the physical node registered by bootstrap
      // exchange. A contact's identity can name several such nodes and is not
      // itself necessarily registered. Use its authenticated device shares,
      // retaining the same invite pin as the ordinary dial path.
      final devices = _contactDevices[peer.hex]?.values ?? const <NodeId>[];
      final targets = [
        for (final device in devices)
          if ((_peerEndpoints[device.hex] ?? const <String>[]).any(
            (uri) => _invitePresents(uri, device, alsoAccepts: peer),
          ))
            device,
      ];
      if (targets.isEmpty) targets.add(peer); // legacy/no-device exchange
      final winner = await _racePunches(
        peer,
        targets,
        punch,
        messaging: automatic,
      );
      if (winner != null &&
          await _allowsAttempt(peer, messaging: automatic) &&
          !_disposed &&
          !_retiredDevices.contains(winner.hex)) {
        // Only a device already pinned above can become a physical route.
        if (winner != peer) {
          _liveDevice[peer.hex] = winner;
        } else {
          await _refreshRoute(peer);
        }
        _fallbackReason.remove(peer.hex);
        return true;
      }
    } else {
      _fallbackReason[peer.hex] = 'direct session unavailable';
    }

    // Rung 4 — relay fallback (the caller downgrades to relay). Reason stays
    // for the transport badge / log.
    return false;
  }

  Future<P2PPunchResult> _sharedPunch(
    NodeId target,
    Future<P2PPunchResult> Function(Uint8List) punch,
  ) => _punchInFlight.putIfAbsent(target.hex, () {
    late final Future<P2PPunchResult> work;
    work = Future.sync(() => punch(target.bytes))
        .timeout(const Duration(seconds: 11))
        .whenComplete(() {
          if (identical(_punchInFlight[target.hex], work)) {
            _punchInFlight.remove(target.hex);
          }
        });
    return work;
  });

  Future<NodeId?> _racePunches(
    NodeId peer,
    List<NodeId> targets,
    Future<P2PPunchResult> Function(Uint8List) punch, {
    required bool messaging,
  }) async {
    final result = Completer<NodeId?>();
    var next = 0;
    var active = 0;
    var backupStarted = false;
    String reason = 'direct punch timed out';
    final deadline = Timer(const Duration(seconds: 10), () {
      if (!result.isCompleted) result.complete(null);
    });
    Future<void> worker() async {
      active++;
      try {
        while (!_disposed && !result.isCompleted && next < targets.length) {
          final target = targets[next++];
          try {
            if (!await _allowsAttempt(peer, messaging: messaging)) {
              if (!result.isCompleted) result.complete(null);
              return;
            }
            if (_disposed || result.isCompleted) return;
            if (_retiredDevices.contains(target.hex)) continue;
            final observed = await _sharedPunch(target, punch);
            if (_disposed || result.isCompleted) return;
            if (observed.connected || await _admitted(target)) {
              if (!result.isCompleted) result.complete(target);
              return;
            }
            reason = observed.reason;
          } catch (_) {
            reason = 'direct punch failed';
          }
        }
      } finally {
        active--;
        if ((next >= targets.length || _disposed) &&
            active == 0 &&
            !result.isCompleted) {
          result.complete(null);
        }
      }
    }

    unawaited(worker());
    final hedge = Timer(const Duration(milliseconds: 350), () {
      if (!result.isCompleted && next < targets.length && !backupStarted) {
        backupStarted = true;
        unawaited(worker());
      }
    });
    final winner = await result.future;
    deadline.cancel();
    hedge.cancel();
    if (winner == null && !_disposed) _fallbackReason[peer.hex] = reason;
    return winner;
  }

  Future<bool> _contactAdmitted(NodeId peer) async {
    // An authenticated endpoint exchange may route this contact identity to
    // a different physical node. Reuse that live session before launching
    // another host-dial/punch ladder. Preserve the canonical/legacy fallback
    // when a cached device route has gone away. Device validation/selection
    // in _refreshRoute still asks about each exact physical node.
    final device = routeFor(peer);
    if (device != null && device != peer && await _admitted(device)) {
      return true;
    }
    return _admitted(peer);
  }

  Future<bool> _admitted(NodeId peer) async =>
      await _observeAdmission(peer) ?? false;

  Future<bool?> _observeAdmission(NodeId peer) async {
    try {
      final key = peer.hex;
      final pending = _admissionInFlight.putIfAbsent(key, () {
        late final Future<({bool admitted, bool hasCert})> request;
        request = Future.sync(() => _pnetStatus(peer.bytes))
            .timeout(const Duration(seconds: 5))
            .whenComplete(() {
              if (identical(_admissionInFlight[key], request)) {
                _admissionInFlight.remove(key);
              }
            });
        return request;
      });
      // The Dart waiter can expire sooner than the native request. Retain the
      // actual in-flight operation until it settles or its address changes.
      final status = await pending.timeout(_admissionDeadline);
      return status.admitted;
    } catch (e) {
      devLog(() => 'xVeil[p2p]: pnet status failed for ${peer.short}: $e');
      return null;
    }
  }

  /// Inbound endpoints frame from an accepted contact. Mutual consent: OUR
  /// policy decides whether we act at all (dial + reply); a denied peer's
  /// frame is dropped without an answer (no policy oracle for the sender —
  /// silence is indistinguishable from an older build).
  /// File one candidate under the sibling that declared it, or — for a frame
  /// from a build that declares nothing — under the key its invite presents,
  /// exactly as before.
  static void _fileUnder(
    Map<String, NodeId> deviceById,
    Map<String, List<String>> urisById,
    NodeId presented,
    String uri,
    NodeId? sibling,
  ) {
    final key = sibling ?? presented;
    deviceById[key.hex] = key;
    (urisById[key.hex] ??= []).add(uri);
  }

  void _onFrame(
    NodeId peer,
    String bodyJson, {
    bool requireDeviceProof = false,
  }) {
    unawaited(() async {
      // Every early exit names its reason in the dev log. The WIRE stays
      // silent for a denied peer (no policy oracle for the sender), but a
      // silent local drop already cost a live-stand session: both call-time
      // exchanges vanished without a trace and the call fell back to relay
      // (2026-07-24). The outer catch also covers a throwing policy/provider
      // read — an exception in this unawaited closure is otherwise invisible.
      try {
        if (_disposed) return;
        if (!await _localAllowsP2P(
          peer,
        ).timeout(_endpointReadDeadline, onTimeout: () => false)) {
          devLog(
            () =>
                'xVeil[p2p]: drop endpoints from ${peer.short} '
                '(local policy denies)',
          );
          return;
        }
        List<String> uris;
        int ts;
        bool reshareRequested;
        // The sender's device, when the frame names one.
        String? declaredDevice;
        Object? proof;
        try {
          final m = jsonDecode(bodyJson);
          if (m is! Map || m['v'] != 1) {
            devLog(
              () =>
                  'xVeil[p2p]: drop endpoints from ${peer.short} '
                  '(unsupported frame version)',
            );
            return;
          }
          ts = (m['ts'] as num?)?.toInt() ?? 0;
          reshareRequested = m['r'] == 1;
          proof = m['y'];
          final declared = m['d'];
          declaredDevice = declared is String && declared.isNotEmpty
              ? declared
              : null;
          uris = [
            for (final e in (m['e'] as List? ?? const []))
              if (e is String && e.isNotEmpty) e,
          ];
        } catch (_) {
          devLog(
            () =>
                'xVeil[p2p]: drop endpoints from ${peer.short} '
                '(unparseable frame)',
          );
          return;
        }
        if (uris.isEmpty || uris.length > _maxEndpointsPerFrame) {
          devLog(
            () =>
                'xVeil[p2p]: drop endpoints from ${peer.short} '
                '(endpoint count ${uris.length})',
          );
          return;
        }
        // Group candidates by the device their invite PRESENTS. Ordinarily
        // that is [peer] itself and this makes one group. But mail between
        // my own devices is sealed AS the identity, so a sibling's share can
        // arrive carrying the identity's node id — MY OWN — as its wire
        // source; under the old single-key flow those candidates were stored
        // under a peer nobody would ever dial and then died one by one in
        // binding ("invite names …"). Re-keying is allowed ONLY toward a
        // device of my own identity document, from a sender that is my own
        // identity/device — a candidate naming any third party is dropped
        // exactly as before, so an accepted contact still cannot make us
        // dial a node we never chose.
        NodeId me;
        try {
          me = await _selfNode?.call() ?? _myIdentity().nodeId;
        } catch (_) {
          me = _myIdentity().nodeId;
        }
        final ownSender =
            peer == me ||
            await _isOwnDevice(peer).timeout(_endpointReadDeadline);
        if (_disposed) return;
        // A shared-identity seal alone cannot attribute a device. Reject
        // unsigned, mismatched and LAN-only offers before caching or dialing.
        if (requireDeviceProof &&
            (!ownSender ||
                peer == me ||
                declaredDevice != peer.hex ||
                _retiredDevices.contains(peer.hex) ||
                yggdrasilListener?.canAdvertise != true ||
                proof == null ||
                !uris.any(YggdrasilBinding.isAddress))) {
          return;
        }
        bool Function(YggdrasilBinding)? delegated;
        Future<void> Function(NodeId)? provision;
        if (yggdrasilListener?.canAdvertise != true || proof == null) {
          // Older releases may include an unsigned Yggdrasil address
          // alongside usable LAN candidates. Never retain that address.
          uris = uris.where((u) => !YggdrasilBinding.isAddress(u)).toList();
          if (uris.isEmpty) return;
        } else if (uris.any(YggdrasilBinding.isAddress)) {
          if (declaredDevice == null) {
            return;
          }
          final binding = await yggdrasilBinding?.call().timeout(
            _endpointReadDeadline,
          );
          if (_disposed ||
              binding == null ||
              yggdrasilListener?.canAdvertise != true) {
            return;
          }
          final author = ownSender
              ? binding.signer.selfId
              : _messaging.identityOfDevice(peer) ?? peer;
          final deviceKey = declaredDevice;
          final signedUris = uris;
          bool valid(YggdrasilBinding verifier) => verifier.accepts(
            proof,
            author,
            me,
            deviceKey,
            ts,
            signedUris,
            reshareRequested,
            _now(),
          );
          if (!valid(binding)) return;
          if (requireDeviceProof) {
            if (proof is! Map || proof['to'] != me.hex) return;
            uris = uris.where(YggdrasilBinding.isAddress).toList();
            if (uris.length != 1) return;
          }
          final mesh = embeddedYggdrasil;
          if (mesh != null) {
            provision = (device) async {
              if (device.hex != deviceKey ||
                  _retiredDevices.contains(deviceKey)) {
                return;
              }
              final offer = uris.where(YggdrasilBinding.isAddress).singleOrNull;
              if (offer == null) return;
              await mesh.acceptSignedEndpoint(
                BootstrapInvite.parse(offer),
                peer,
                () async {
                  if (_disposed || !_lanListenEnabled()) return false;
                  final allowed = await _localAllowsP2P(
                    peer,
                  ).timeout(_endpointReadDeadline, onTimeout: () => false);
                  return allowed &&
                      !_disposed &&
                      _lanListenEnabled() &&
                      mesh.listener.canAdvertise &&
                      !_retiredDevices.contains(deviceKey) &&
                      _peerEndpointTs[device.hex] == ts &&
                      valid(binding);
                },
              );
            };
          }
          if (!ownSender && author == peer && deviceKey != peer.hex) {
            delegated = valid;
          }
          if (!await _localAllowsP2P(
                peer,
              ).timeout(_endpointReadDeadline, onTimeout: () => false) ||
              _disposed ||
              yggdrasilListener?.canAdvertise != true) {
            return;
          }
        }
        if (!ownSender) {
          NodeId? declared;
          if (declaredDevice != null) {
            try {
              declared = NodeId.fromHex(declaredDevice);
            } catch (_) {
              // Keep processing the identity-level addresses.
              declared = null;
            }
          }
          final device = declared;
          final verifiedDevice =
              device != null &&
              (delegated != null ||
                  _messaging.identityOfDevice(device) == peer);
          // Old shares name the contact key. A new transport-key share must
          // bind its declared device through authenticated inbound evidence;
          // the untrusted `d` field alone cannot authorize a third-party dial.
          final legacyIdentityCandidates = uris.every((uri) {
            try {
              return BootstrapInvite.parse(uri).nodeId == peer;
            } catch (_) {
              return false;
            }
          });
          // Each device owns its own timeline. Preserve the newest identity
          // address as the fallback for callers that know only the contact.
          final updatesIdentity = ts > (_peerEndpointTs[peer.hex] ?? 0);
          final updatedDevice =
              device != null &&
                  device != peer &&
                  device != me &&
                  ts > (_peerEndpointTs[device.hex] ?? 0) &&
                  (verifiedDevice || legacyIdentityCandidates)
              ? device
              : null;
          if (!updatesIdentity && updatedDevice == null) {
            devLog(() => 'xVeil[p2p]: drop stale endpoints from ${peer.short}');
            return;
          }
          if (updatesIdentity) {
            _peerEndpointTs[peer.hex] = ts;
            if (updatedDevice != null &&
                verifiedDevice &&
                uris.every((uri) => _invitePresents(uri, updatedDevice))) {
              _contactEndpointOwner[peer.hex] = updatedDevice;
            } else {
              _contactEndpointOwner.remove(peer.hex);
            }
            _rememberPeerEndpoints(peer.hex, uris);
            if (yggdrasilListener != null &&
                yggdrasilContacts != null &&
                _lanListenEnabled()) {
              unawaited(
                yggdrasilContacts!.remember(
                  peer,
                  _contactEndpointOwner[peer.hex] ?? peer,
                  uris,
                  _now(),
                ),
              );
            }
          }
          if (updatedDevice != null) {
            _delegatedOffers.remove(updatedDevice.hex);
            if (delegated != null) {
              _delegatedOffers[updatedDevice.hex] = delegated;
            }
            _peerEndpointTs[updatedDevice.hex] = ts;
            _rememberPeerEndpoints(updatedDevice.hex, uris);
            (_contactDevices[peer.hex] ??= {})[updatedDevice.hex] =
                updatedDevice;
          }
          devLog(
            () =>
                'xVeil[p2p]: peer ${peer.short} shared ${uris.length} '
                'endpoint(s)${reshareRequested ? ' (reshare requested)' : ''}',
          );
          await provision?.call(updatedDevice ?? peer);
          if (_disposed) return;
          // Symmetric warm-up: answer with ours (forced fresh when the peer
          // asked — call-time mutual exchange — else throttled), then dial
          // theirs. The reply never re-requests a reshare, so the exchange
          // settles in one round trip each way rather than ping-ponging.
          unawaited(maybeShare(peer, force: reshareRequested));
          if (!updatesIdentity) {
            await _dialPeer(updatedDevice!, presentsIdentity: peer);
            return;
          }
          final endpointOwner = _contactEndpointOwner[peer.hex];
          await _dialPeer(
            endpointOwner ?? peer,
            presentsIdentity: endpointOwner == null ? null : peer,
          );
          // Every device of this contact we hold an address for, not only the
          // one that spoke last. A session to each is what lets delivery
          // survive the device that held the old one going away.
          for (final device in [...?_contactDevices[peer.hex]?.values]) {
            if (_disposed || _peerEndpointTs[peer.hex] != ts) return;
            if (device == endpointOwner) continue;
            await _dialPeer(device, presentsIdentity: peer);
          }
          return;
        }
        // MY OWN identity/device sent this. Mail between my devices is
        // sealed AS the identity, so the wire source may be my own node id
        // and cannot key anything: under the old single-key flow a
        // sibling's candidates were stored under a peer nobody would ever
        // dial and then died one by one in binding ("invite names …").
        // Re-key each candidate by the node its invite PRESENTS — but only
        // toward my own identity document, so a candidate naming any third
        // party is dropped exactly as before.
        //
        // Two subtleties, both measured on the stand:
        // - "me" must be the TRANSPORT node id, not the identity invite's:
        //   on a sibling the two differ, and with the identity as "me" every
        //   candidate the master shared (they all present the shared
        //   identity key) was skipped as this node's own echo — twenty-eight
        //   drained shares processed in total silence.
        // - devices SHARE the identity key, so the presented id cannot tell
        //   a sibling's candidate from my own echoed one. The ADDRESS can:
        //   a candidate carrying one of the URIs this node currently mints
        //   is my own share coming back; any other address under the
        //   identity's key is a sibling worth dialing (the dial pins the
        //   identity key — exactly what the master presents).
        final Set<String> myCurrentUris;
        try {
          myCurrentUris = (await _mintLocalUris()).toSet();
        } catch (_) {
          return; // cannot tell echoes apart — better silent than self-dial
        }
        // WHO TO FILE THESE UNDER.
        //
        // The presented key cannot say: both of my devices publish under the
        // identity's key, so a sibling's candidate and my own echoed one look
        // identical, and everything landed under the identity — a name the
        // device group never dials. When the sender names its device, that is
        // the answer, and it is trustworthy exactly here: only my own identity
        // can authenticate as my own identity, so the claim comes from one of
        // my devices. It is refused when it names THIS node (an echo dressed
        // as a sibling would make us dial ourselves).
        NodeId? sibling;
        if (declaredDevice != null) {
          try {
            final claimed = NodeId.fromHex(declaredDevice);
            if (claimed != me) sibling = claimed;
          } catch (_) {
            // A malformed claim is no claim; the presented key still decides.
          }
        }
        final deviceById = <String, NodeId>{};
        final urisById = <String, List<String>>{};
        for (final uri in uris) {
          final NodeId presented;
          try {
            presented = BootstrapInvite.parse(uri).nodeId;
          } catch (_) {
            devLog(
              () =>
                  'xVeil[p2p]: drop endpoint from ${peer.short} '
                  '(unparseable invite)',
            );
            continue;
          }
          if (myCurrentUris.contains(uri)) {
            // My own share, echoed back through the identity mailbox.
            continue;
          }
          if (presented == me) {
            // The shared identity key at an address that is not mine — a
            // sibling. Never dialed when it could be THIS node (see above).
            _fileUnder(deviceById, urisById, presented, uri, sibling);
            continue;
          }
          if (presented != peer && !await _isOwnDevice(presented)) {
            devLog(
              () =>
                  'xVeil[p2p]: drop endpoint from ${peer.short} '
                  '(invite names ${presented.short})',
            );
            continue;
          }
          _fileUnder(deviceById, urisById, presented, uri, sibling);
        }
        final stored = <NodeId>[];
        for (final entry in deviceById.entries) {
          final device = entry.value;
          if (_retiredDevices.contains(device.hex)) continue;
          final group = urisById[entry.key]!;
          final prevTs = _peerEndpointTs[device.hex] ?? 0;
          if (ts <= prevTs) {
            devLog(
              () =>
                  'xVeil[p2p]: drop endpoints from ${device.short} '
                  '(stale ts $ts <= $prevTs)',
            );
            continue;
          }
          _peerEndpointTs[device.hex] = ts;
          _rememberPeerEndpoints(device.hex, group);
          devLog(
            () =>
                'xVeil[p2p]: peer ${device.short} shared ${group.length} '
                'endpoint(s)${reshareRequested ? ' (reshare requested)' : ''}',
          );
          await provision?.call(device);
          if (_disposed) return;
          stored.add(device);
        }
        // The reply goes to each device that actually shared — replying to
        // the wire source would be replying to this node's own name when
        // the attribution collapsed.
        for (final device in stored) {
          unawaited(maybeShare(device, force: reshareRequested));
        }
        for (final device in stored) {
          await _dialPeer(device);
        }
      } catch (e) {
        devLog(
          () => 'xVeil[p2p]: endpoints frame from ${peer.short} failed: $e',
        );
      }
    }());
  }

  /// Redeem the peer's endpoint URIs until a direct session is admitted.
  /// Single-flight per peer; each URI gets a short admitted-poll window (the
  /// node keeps re-dialing registered peers in the background afterwards).
  ///
  /// Every candidate is bound to [peer] or a device already authenticated as
  /// belonging to that identity before it is joined. Without that, an ACCEPTED
  /// contact — the only sender that reaches this
  /// path — could name a third party's identity/address and make us open a
  /// session with, and register, a node we never chose. The daemon's own join
  /// path already pins its issuer (`expected_issuer_pk`); this is the app-side
  /// half of the same admission.
  ///
  /// [presentsIdentity] widens the pin for a CONTACT'S device: every device of
  /// one identity mints under that identity's key, so a candidate filed under
  /// a device presents the identity and not the device id — the same reason
  /// [_isOwnDevice] widens it for our own siblings below. It accepts ONLY the
  /// contact whose frame carried the address, so a candidate naming any third
  /// party still dies exactly as before, which is the whole point of the pin.
  Future<void> _dialPeer(
    NodeId peer, {
    NodeId? presentsIdentity,
    String? resumeMesh,
    bool messaging = false,
  }) async {
    if (_disposed) return;
    final key = peer.hex;
    if ((_peerEndpoints[key]?.isEmpty ?? true) || _dialing.containsKey(key)) {
      return;
    }
    var changed = _dialing[key] = Completer<void>();
    final link = _meshChanged;
    try {
      // A sibling's invite can present our shared identity key even though
      // the address is stored under the sibling's device ID.
      NodeId? alsoAccepts = presentsIdentity;
      if (alsoAccepts == null &&
          await _isOwnDevice(
            peer,
          ).timeout(_endpointReadDeadline, onTimeout: () => false)) {
        try {
          alsoAccepts = _myIdentity().nodeId;
        } catch (_) {
          alsoAccepts = null;
        }
      }
      while (!_disposed) {
        if (changed.isCompleted) {
          // Coalesce updates that arrive while waiting for consent. Keep the
          // lane until the old join responds, as joins overwrite the daemon's
          // stored address for this peer.
          if (!await _localAllowsP2P(
                presentsIdentity ?? peer,
              ).timeout(_endpointReadDeadline, onTimeout: () => false) ||
              _disposed) {
            return;
          }
          // A fresh authenticated announcement supersedes a reconnect.
          resumeMesh = null;
          changed = _dialing[key] = Completer<void>();
        }
        if (presentsIdentity == null &&
            _contactEndpointOwner.containsKey(key)) {
          // A new authenticated offer moved contact dialing to its device.
          return;
        }
        await _dialEndpointBatch(
          peer,
          resumeMesh == null ? _peerEndpoints[key]! : [resumeMesh],
          alsoAccepts: alsoAccepts,
          policyOwner: presentsIdentity ?? peer,
          messaging: messaging,
          changed: changed,
          link: resumeMesh == null ? null : link,
        );
        if (!changed.isCompleted) return;
      }
    } finally {
      _dialing.remove(key);
      final pending = _pendingMeshReturns.remove(key);
      if (pending != null && !_disposed) {
        unawaited(_resumeMesh(peer, pending.owner, pending.target));
      }
    }
  }

  Future<List<String>> _readLocalAddresses(Duration deadline) async {
    try {
      return (await _localAddresses().timeout(deadline)).toSet().toList();
    } catch (_) {
      return const [];
    }
  }

  /// Only a candidate on a plausibly local subnet gets precedence over a
  /// public address. Other private addresses remain fallback candidates.
  Future<List<String>> _orderedDialCandidates(List<String> uris) async {
    String? host(String uri) {
      try {
        return Uri.parse(BootstrapInvite.parse(uri).transport ?? '').host;
      } catch (_) {
        return null;
      }
    }

    final hosts = {for (final uri in uris) uri: host(uri)};
    final private = uris.where((uri) => _isPrivateV4(hosts[uri] ?? ''));
    final public = uris.where(
      (uri) => hosts[uri] != null && !_isPrivateV4(hosts[uri]!),
    );
    // Do not require a public candidate to rank LAN addresses. A desktop
    // commonly advertises only private addresses, including unrelated VM and
    // VPN adapters. In that case preserving interface order can replace a
    // viable LAN dial with an unreachable virtual-adapter address.
    if (private.isEmpty) return uris;
    final local = await _readLocalAddresses(const Duration(milliseconds: 200));
    String subnet(String ip) => ip.split('.').take(3).join('.');
    final subnets = local.map(subnet).toSet();
    final nearby = private
        .where((uri) => subnets.contains(subnet(hosts[uri]!)))
        .toList();
    return [
      if (nearby.isNotEmpty) nearby.first,
      ...public,
      for (final uri in uris)
        if (!public.contains(uri) && (nearby.isEmpty || uri != nearby.first))
          uri,
    ];
  }

  // The passive side still waits for admission before trying another route.
  Future<void> _joinUnlessListening(BootstrapInvite invite) async {
    if (embeddedYggdrasil?.listensFor(invite) == true) return;
    await _joinEndpoint(invite.toUri());
  }

  Future<void> _dialEndpointBatch(
    NodeId peer,
    List<String> uris, {
    required NodeId? alsoAccepts,
    required NodeId policyOwner,
    required bool messaging,
    required Completer<void> changed,
    required Completer<void>? link,
  }) async {
    // Cancel only the waits around a return. A native join already in
    // progress must finish before the next one can take ownership.
    bool current() =>
        !_disposed && !changed.isCompleted && link?.isCompleted != true;
    final superseded = Future.any<void>([
      changed.future,
      if (link != null) link.future,
    ]).then((_) => false);
    Future<bool> admitted(NodeId device) =>
        Future.any([_admitted(device), superseded]);

    final ordered = await _orderedDialCandidates(uris);
    for (var index = 0; index < ordered.length; index++) {
      final uri = ordered[index];
      if (!current()) break;
      if (await admitted(peer)) return;
      if (!current()) break;
      NodeId target = peer;
      final bool mesh;
      final BootstrapInvite invite;
      try {
        invite = BootstrapInvite.parse(uri);
        final transport = invite.transport ?? '';
        mesh = isYggdrasilTransport(transport);
        if (mesh &&
            (yggdrasilListener?.canAdvertise != true ||
                !_lanListenEnabled() ||
                !transport.startsWith('tcp://') ||
                !await yggdrasilListener!.hasLocalAddress() ||
                !current())) {
          continue;
        }
        if (mesh &&
            alsoAccepts != null &&
            !_messaging.deviceProofAllowed(alsoAccepts, peer)) {
          final recheck = _delegatedOffers[peer.hex];
          if (recheck != null) {
            final verifier = await yggdrasilBinding?.call().timeout(
              _endpointReadDeadline,
            );
            if (!current() || verifier == null || !recheck(verifier)) continue;
          } else if (!await _isOwnDevice(
            peer,
          ).timeout(_endpointReadDeadline, onTimeout: () => false)) {
            continue;
          }
        }
        final presented = invite.nodeId;
        if (_messaging.identityOfDevice(presented) == peer) {
          target = presented;
        }
      } catch (_) {
        continue;
      }
      if (!_invitePresents(uri, target, alsoAccepts: alsoAccepts)) continue;
      if (target != peer && await admitted(target)) return;
      if (!current()) break;
      if (!await _allowsAttempt(policyOwner, messaging: messaging) ||
          !current() ||
          _retiredDevices.contains(peer.hex) ||
          _retiredDevices.contains(target.hex)) {
        return;
      }
      if (mesh &&
          (!_lanListenEnabled() || yggdrasilListener?.canAdvertise != true)) {
        continue;
      }
      try {
        await _joinUnlessListening(invite);
      } catch (e) {
        devLog(() => 'xVeil[p2p]: join failed for ${peer.short}: $e');
        continue;
      }
      // Leave time for the session to come up before trying another address.
      // A changed list retires this poll, so the fresh address can join now.
      final polls = index + 1 < ordered.length ? 2 : 4;
      for (var i = 0; i < polls && current(); i++) {
        await Future.any([
          Future<void>.delayed(const Duration(milliseconds: 400)),
          changed.future,
          if (link != null) link.future,
        ]);
        if (!current()) break;
        if (await admitted(target) && current()) {
          devLog(() => 'xVeil[p2p]: direct session up with ${peer.short}');
          return;
        }
      }
    }
  }

  /// Whether [uri] is a parseable bootstrap invite that presents [peer]'s own
  /// identity. An unparseable or foreign-identity candidate is dropped with a
  /// named, address-free reason — never dialed.
  /// [alsoAccepts] is the ONE other key a candidate may present, and it is
  /// only ever my own identity's, only for my own device — see [_dialPeer].
  bool _invitePresents(String uri, NodeId peer, {NodeId? alsoAccepts}) {
    final NodeId presented;
    try {
      presented = BootstrapInvite.parse(uri).nodeId;
    } catch (_) {
      devLog(
        () =>
            'xVeil[p2p]: drop endpoint from ${peer.short} '
            '(unparseable invite)',
      );
      return false;
    }
    if (presented != peer && presented != alsoAccepts) {
      devLog(
        () =>
            'xVeil[p2p]: drop endpoint from ${peer.short} '
            '(invite names ${presented.short})',
      );
      return false;
    }
    return true;
  }

  /// Build one bootstrap URI per usable local address: identity (pubkey +
  /// nonce + algo) from the running stack, transport `tcp://<ip>:<port>`.
  ///
  /// Stage B: additionally append the server-reflexive candidate — the
  /// node's own listener as rewritten by the srflx NAT probe
  /// (`tcp://<observed external ip>:<listenPort>`). LAN candidates stay
  /// FIRST so a same-network peer dials the cheap route before trying the
  /// external one. A bare dial to the external address works for
  /// port-forwarded / full-cone NATs; symmetric/CGNAT still needs the punch
  /// layer and falls back to relay honestly.
  Future<List<String>> _mintLocalUris() async {
    final port = _listenPort();
    if (port <= 0) return const [];
    final scheme = _listenScheme();
    if (scheme != 'tcp' && scheme != 'quic') return const [];
    final BootstrapInvite identity;
    final transportIdentity = _myTransportIdentity;
    if (transportIdentity == null) {
      identity = _myIdentity(); // Legacy/test transport without its own key.
    } else {
      try {
        identity = await transportIdentity().timeout(_endpointReadDeadline);
        final node = await _selfNode?.call().timeout(_endpointReadDeadline);
        if (node != null && identity.nodeId != node) {
          devLog(() => 'xVeil[p2p]: transport invite names another node');
          return const [];
        }
      } catch (_) {
        devLog(() => 'xVeil[p2p]: transport invite unavailable');
        return const [];
      }
    }
    // Neither address source owns the other. The public listener can be
    // useful even when the OS interface enumeration stalls.
    final sources = await Future.wait([
      _readLocalAddresses(_endpointReadDeadline),
      _srflxAddresses(port, scheme: scheme, exclude: const {}),
    ]);
    final addrs = sources[0];
    final srflx = sources[1].where((ip) => !addrs.contains(ip)).toList();

    // Reserve a place for the externally reachable candidate when one exists.
    final mesh = yggdrasilListener;
    final ygg = mesh != null && mesh.canAdvertise ? mesh.transport : null;
    final localBudget =
        _maxEndpointsPerFrame - (srflx.isEmpty ? 0 : 1) - (ygg == null ? 0 : 1);
    final transports = [
      for (final ip in addrs.take(localBudget)) '$scheme://$ip:$port',
      ?ygg,
      for (final ip in srflx) '$scheme://$ip:$port',
    ];
    return [
      for (final t in transports.take(_maxEndpointsPerFrame))
        BootstrapInvite(
          publicKey: identity.publicKey,
          nonce: identity.nonce,
          algo: identity.algo,
          transport: t,
        ).toUri(),
    ];
  }

  /// Public IPv4 hosts of our own listener as the daemon currently
  /// advertises it — non-empty only after the node's srflx probe rewrote
  /// the wildcard listener host to the observed external IP.
  Future<List<String>> _srflxAddresses(
    int listenPort, {
    required String scheme,
    required Set<String> exclude,
  }) async {
    final query = _listenTransports;
    if (query == null) return const [];
    List<String> uris;
    try {
      uris = await query().timeout(_endpointReadDeadline);
    } catch (e) {
      devLog(() => 'xVeil[p2p]: listen transports unavailable: $e');
      return const [];
    }
    final out = <String>[];
    for (final uri in uris) {
      // `srflx://ip:port` = raw observed external address (the port is the
      // probe session's NAT mapping — we substitute our own listen port).
      // `<scheme>://ip:<listenPort>` = an operator-advertised listener that
      // happens to be ours; usable verbatim without changing TCP/QUIC.
      final srflx = RegExp(r'^srflx://([0-9.]+):\d+$').firstMatch(uri);
      final advertised = RegExp(
        '^${RegExp.escape(scheme)}://([0-9.]+):(\\d+)\$',
      ).firstMatch(uri);
      final String host;
      if (srflx != null) {
        host = srflx.group(1)!;
      } else if (advertised != null &&
          int.tryParse(advertised.group(2)!) == listenPort) {
        host = advertised.group(1)!;
      } else {
        continue;
      }
      if (host == '0.0.0.0' ||
          host.startsWith('127.') ||
          _isPrivateV4(host) ||
          exclude.contains(host) ||
          out.contains(host)) {
        continue;
      }
      out.add(host);
    }
    return out;
  }

  /// Private (RFC1918) IPv4 addresses of this device's live interfaces —
  /// the LAN-dialable set. Cellular/carrier-NAT and public addresses are
  /// excluded for now: without hole punching a bare dial to them can't work,
  /// and each extra URI costs the receiver a dial-poll window.
  static Future<List<String>> _defaultLocalAddresses() async {
    try {
      final ifaces = await NetworkInterface.list(
        includeLinkLocal: false,
        type: InternetAddressType.IPv4,
      );
      final out = <String>[];
      for (final i in ifaces) {
        for (final a in i.addresses) {
          if (a.isLoopback) continue;
          if (_isPrivateV4(a.address)) out.add(a.address);
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  static bool _isPrivateV4(String ip) {
    final p = ip.split('.').map(int.tryParse).toList();
    if (p.length != 4 || p.any((x) => x == null)) return false;
    final a = p[0]!, b = p[1]!;
    return a == 10 ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168);
  }
}

/// The endpoint service for the ACTIVE identity's messaging pipeline. Null when
/// the real stack isn't up (loopback/dev transport) — call negotiation then
/// falls back to the native admission gate alone, as before this epic.
final p2pEndpointServiceProvider = Provider<P2PEndpointService?>((ref) {
  final messaging = ref.watch(messagingServiceProvider);
  final transport = ref.read(veilTransportProvider);
  final stack = ref.watch(realStackProvider);
  if (transport is! VeilFlutterTransport || stack == null) return null;
  final svc = P2PEndpointService(
    messaging,
    nodeBoot: stack,
    localAllowsP2P: (peer) =>
        ref.read(p2pPolicyProvider.notifier).allowsPeer(peer),
    messagingAllowsP2P: (peer) =>
        ref.read(p2pPolicyProvider.notifier).allowsMessagingPeer(peer),
    isOwnDevice: (peer) async =>
        await ref.read(groupServiceProvider)?.isMyDeviceOrMaster(peer) ?? false,
    selfNode: () => transport.nodeId(),
    joinEndpoint: transport.joinP2PEndpoint,
    pnetStatus: transport.peerPnetStatus,
    myIdentity: () => stack.myInvite,
    myTransportIdentity: () async =>
        BootstrapInvite.parse(await transport.createInvite()),
    yggdrasilListener: stack.yggdrasilListener,
    embeddedYggdrasil: stack.embeddedYggdrasil,
    yggdrasilBinding: () async {
      final signer = await ref.read(groupSignerProvider.future);
      if (!ref.mounted || signer is! NativeGroupSigner) return null;
      return YggdrasilBinding(signer);
    },
    yggdrasilContacts: stack.yggdrasilListener == null
        ? null
        : YggdrasilContacts(ref.watch(storageProvider)),
    listenPort: () => stack.listenPort,
    listenScheme: () => stack.listenScheme,
    lanListenEnabled: () => stack.lanListen,
    listenTransports: transport.listenTransports,
    ownDevices: () async =>
        await ref.read(groupServiceProvider)?.addressableOwnDevices() ??
        const [],
    acceptedPeers: () async {
      final conversations = await ref.read(storageProvider).loadConversations();
      final seen = <String>{};
      return [
        for (final c in conversations)
          if (c.peer.canMessage && seen.add(c.peer.nodeId.hex)) c.peer.nodeId,
      ];
    },
    attemptHolePunch: (peer) async {
      final status = await transport.attemptP2PHolePunch(peer);
      return (
        connected: status == VeilHolePunchStatus.connected,
        reason: p2pPunchReasonPhrase(status),
      );
    },
  )..start();
  final mesh = stack.embeddedYggdrasil;
  if (mesh != null) {
    ref.listen(p2pPolicyProvider, (_, _) {
      unawaited(mesh.recheck(svc._localAllowsP2P));
    });
  }
  // The link that gives a CONVERSATION a direct route. Without it the ladder
  // exists but nothing in messaging ever calls it, which is exactly the state
  // this replaces.
  // …and the link back: when the ladder gets a route, whatever is queued for
  // that peer should stop waiting out a backoff measured for a peer we could
  // not reach.
  // …and when that route is to one of MY OWN devices, ask it what I missed:
  // a session coming up is exactly when "nothing was lost meanwhile" cannot
  // be assumed. Once a minute at most, whatever the ladder does.
  final pullClock = startElapsedClock();
  DateTime? lastOwnDevicePull;
  svc.onDirectSessionUp = (peer) {
    messaging.onDirectSessionUp(peer);
    unawaited(() async {
      final group = ref.read(groupServiceProvider);
      if (group == null || !await group.isMyDeviceOrMaster(peer)) return;
      final now = pullClock();
      final last = lastOwnDevicePull;
      if (last != null && now.difference(last) < const Duration(minutes: 1)) {
        return;
      }
      lastOwnDevicePull = now;
      await group.pullFromMyDevices();
    }());
  };
  // …and which of a peer's devices to address. A map lookup by contract: see
  // MessagingService.routeFor.
  //
  // PLUS MY OWN MASTER, on a linked device. Everything this device sends to its
  // own identity is meant for the master — a linked device does not answer to
  // the identity, the master does — and the identity resolves to one device
  // and travels by the mailbox. Measured on the clean two-device stand
  // (2026-09-22): with the master's device already known, every
  // acknowledgement still went to the identity, live leg and deposit alike.
  // Only the LIVE leg moves: a deposit keeps the identity, because the
  // mailbox is registered under it and a deposit to a device id fails.
  //
  // Cached because this is read per frame and the answer comes from a fold of
  // the device log; refreshed off the hot path. Null on the master itself and
  // while the master has not named its device, which is the old behaviour.
  NodeId? masterDevice;
  Future<void> refreshMaster() async {
    try {
      masterDevice = await ref.read(groupServiceProvider)?.masterDeviceId();
    } catch (_) {
      // Keep the last answer: a failed read says nothing about the master.
    }
  }

  unawaited(refreshMaster());
  final masterTimer = Timer.periodic(
    const Duration(seconds: 30),
    (_) => unawaited(refreshMaster()),
  );
  messaging.routeFor = (peer) => routeIncludingMaster(
    peer: peer,
    contactRoute: svc.routeFor(peer),
    masterDevice: masterDevice,
    selfIdentity: masterDevice == null
        ? null
        : ref.read(groupServiceProvider)?.selfId,
  );
  if (stack.yggdrasilListener != null) {
    messaging.restorePendingRequest = svc.restorePendingRequest;
  }
  messaging.prepareDirectRoute = (peer) {
    // Never toward MYSELF. The master's node id IS the identity address, so
    // its own mirror sends named this node — and the warm then exchanged
    // endpoints with itself over the realtime loop, "met" itself, and
    // stamped its own hex into every per-peer cache (measured on the stand:
    // out/in endpoint pairs 11 ms apart, both this node).
    if (peer.hex == stack.myInvite.nodeId.hex) return;
    unawaited(svc.warmForMessaging(peer));
  };
  // This provider is rebuilt by a node boot (it watches the real stack), and a
  // boot is exactly when our listen port changes under everyone. Tell them.
  unawaited(svc.announceLocalEndpoints());
  ref.onDispose(() {
    masterTimer.cancel();
    messaging.restorePendingRequest = null;
    messaging.prepareDirectRoute = null;
    messaging.routeFor = null;
    svc.onDirectSessionUp = null;
    svc.dispose();
  });
  return svc;
});

/// Short, address-free reason phrase for a non-connected hole-punch outcome —
/// the structured stage name surfaced to the transport badge / `/call_state`
/// / logs. Never carries peer addresses.
String p2pPunchReasonPhrase(VeilHolePunchStatus status) => switch (status) {
  VeilHolePunchStatus.connected => 'direct session up',
  VeilHolePunchStatus.noReflector => 'no NAT reflector',
  VeilHolePunchStatus.signalingTimeout => 'NAT signaling timed out',
  VeilHolePunchStatus.mappingUnusable => 'no usable NAT mapping',
  VeilHolePunchStatus.punchTimeout => 'hole punch timed out',
  VeilHolePunchStatus.quicFailed => 'direct QUIC failed',
  VeilHolePunchStatus.refusedAnonymous => 'anonymous mode',
  VeilHolePunchStatus.unknownPeer => 'peer not yet exchanged',
  VeilHolePunchStatus.unsupported => 'punch unsupported',
  // NOT "no NAT reflector": the daemon could not read its own config, so it
  // never got as far as looking for one. Sending an operator after missing
  // NAT settings when the file itself is the problem is the whole reason this
  // status exists separately.
  VeilHolePunchStatus.configUnavailable => 'node config unreadable',
  VeilHolePunchStatus.unknown => 'direct punch failed',
};
