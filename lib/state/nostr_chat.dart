import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb, listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/ids.dart';
import '../domain/chat.dart' show ContactStatus;
import '../data/node/ratchet_ffi.dart';
import '../data/node/embedded_yggdrasil.dart';
import '../data/node/yggdrasil.dart';
import '../data/storage/storage.dart';
import '../data/transport/nostr_mail.dart';
import '../data/transport/nostr_device_code.dart';
import '../data/transport/veil_flutter_transport.dart';
import '../data/transport/veil_addressing.dart';
import '../data/transport/veil_transport.dart';
import 'messaging.dart';
import 'p2p_policy_controller.dart';
import 'providers.dart';

/// Two independent public routing labels. Possession grants neither the
/// ability to decrypt a message nor the right to impersonate either peer.
class NostrChatCode {
  static String create(NodeId me, NodeId peer) {
    final random = Random.secure();
    final bytes = List.generate(64, (_) => random.nextInt(256));
    return 'xvn1.${me.hex}.${peer.hex}.${base64Url.encode(bytes)}';
  }

  static ({Uint8List incoming, Uint8List outgoing}) parse(
    String code,
    NodeId me,
    NodeId peer,
  ) {
    final fields = code.split('.');
    if (me == peer ||
        fields.length != 4 ||
        fields[0] != 'xvn1' ||
        fields[3].length != 88) {
      throw const FormatException();
    }
    final mine = fields[1] == me.hex && fields[2] == peer.hex;
    if (!mine && !(fields[1] == peer.hex && fields[2] == me.hex)) {
      throw const FormatException();
    }
    final bytes = base64Url.decode(fields[3]);
    if (bytes.length != 64 || base64Url.encode(bytes) != fields[3]) {
      throw const FormatException();
    }
    final first = bytes.sublist(0, 32);
    final second = bytes.sublist(32);
    return (outgoing: mine ? first : second, incoming: mine ? second : first);
  }
}

enum DeviceDiscoveryStatus {
  unknown,
  off,
  unverified,
  denied,
  meshUnavailable,
  suspended,
  configured,
  responded,
  rejected,
  unconfirmed,
  preparationFailed;

  // Reading from a relay does not prove that it accepted our address.
  // Consult these observations only after permission and fallback checks.
  static DeviceDiscoveryStatus observed(NostrChatRoute route) =>
      switch (route.writeFailure) {
        NostrWriteFailure.preparation => preparationFailed,
        NostrWriteFailure.rejected => rejected,
        NostrWriteFailure.timeout ||
        NostrWriteFailure.transport ||
        NostrWriteFailure.unconfirmed => unconfirmed,
        null => route.recentlyResponded ? responded : configured,
      };
}

typedef NostrChatSettings = ({
  String code,
  String urls,
  bool alongsideRelays,
  bool groups,
  bool endpoints,
});

/// An active relay can be on the wrong side of a network partition.
/// Keep the original privacy boundary unless this contact opted in.
bool nostrChatPermitted(
  NodeId peer,
  Iterable<PeerInfo> peers, {
  required bool alongsideRelays,
  bool Function(NodeId)? verifiedDevice,
}) => !peers.any(
  (p) =>
      p.isActive &&
      (p.nodeId == peer ||
          (!alongsideRelays && p.relayCapable != false) ||
          verifiedDevice?.call(p.nodeId) == true),
);

/// Relative to a process-local elapsed clock. A refresh attempt cannot
/// extend this window. Only a new snapshot can replace its deadline.
class NostrCertificateWindow {
  NostrCertificateWindow(Duration now, Duration lifetime)
    : expires = now + lifetime;
  final Duration expires;
  bool current(Duration now) => now < expires;

  Duration nextProbe(Duration now) {
    final lead = expires - now - const Duration(minutes: 5);
    return now + Duration(seconds: lead.inSeconds.clamp(30, 3600));
  }
}

/// A replacement session may bring a new certificate well before expiry.
/// Coalesce admission hints within one polling interval.
class NostrProbeSchedule {
  NostrProbeSchedule(
    this.generation,
    Duration now, [
    NostrCertificateWindow? window,
  ]) : earliest = now + const Duration(seconds: 30),
       scheduled = window?.nextProbe(now) ?? now + const Duration(seconds: 30);

  final int generation;
  final Duration earliest;
  final Duration scheduled;

  bool due(Duration now, int currentGeneration) =>
      now >= scheduled || (generation != currentGeneration && now >= earliest);
}

class NostrChats {
  NostrChats(
    this.me,
    this._store,
    this._transport,
    this._service,
    this._events,
    this._handle, {
    this.endpointPolicy,
    this.deviceDiscovery,
    Stream<bool>? deviceConnectivity,
  }) {
    _deviceLink = deviceConnectivity?.distinct().listen(_deviceLinkChanged);
  }
  StreamSubscription<bool>? _deviceLink;
  final Future<bool> Function(NodeId)? endpointPolicy;
  final Future<bool> Function()? deviceDiscovery;
  final FfiRatchetStateHandle? _handle;
  final _clock = Stopwatch()..start();
  final _refreshAfter = <String, NostrProbeSchedule>{};
  final _saved = <String, ({Uint8List bytes, NostrCertificateWindow window})>{};
  final NodeId me;

  // A restored device can dial under a different key from the chat identity.
  NodeId get deviceId => _transport.deviceNodeId;

  final Storage _store;
  final VeilFlutterTransport _transport;
  final MessagingService _service;
  final NostrMailEvents _events;
  static const _key = 'chat.nostr.routes.v1';
  final _settings = <String, NostrChatSettings>{};
  final _routes = <String, NostrChatRoute>{};
  bool _closed = false;
  bool _saving = false;
  Timer? _timer;
  void Function()? _startPeerObserver;
  late final ready = _restore();
  bool hasCheckpoint(NodeId peer) =>
      !_closed && (_saved[peer.hex]?.window.current(_clock.elapsed) ?? false);

  /// Local observations only. A relay response is not a live peer or an ACK.
  /// Each value records whether this contact allows use alongside Veil relays.
  Map<String, bool> get groupFallbackPolicy => {
    for (final route in _routes.values)
      if (route.groupRelayResponded && hasCheckpoint(route.peer))
        if (settings(route.peer) case final config?)
          route.peer.hex: config.alongsideRelays,
  };

  NostrChatSettings? settings(NodeId peer) => _settings[peer.hex];

  bool isDeviceRoute(NodeId peer) => _lookup(peer)?.deviceRoute != null;

  /// Local observation only. Do not fetch offers or probe relays from the UI.
  Future<DeviceDiscoveryStatus> deviceDiscoveryStatus(
    NodeId peer,
    List<PeerInfo>? peers,
  ) async {
    if (!await ready || _closed) return DeviceDiscoveryStatus.unknown;
    final route = _lookup(peer);
    if (route?.deviceRoute == null) return DeviceDiscoveryStatus.off;
    final config = settings(peer)!;
    final DeviceDiscoveryStatus status;
    if (!await route!.accepted()) {
      status = DeviceDiscoveryStatus.unverified;
    } else if (await endpointPolicy?.call(peer) != true) {
      status = DeviceDiscoveryStatus.denied;
    } else if (await deviceDiscovery?.call() != true) {
      status = DeviceDiscoveryStatus.meshUnavailable;
    } else if (peers == null) {
      status = DeviceDiscoveryStatus.unknown;
    } else if (!_permitsFallback(peer, peers, config)) {
      status = DeviceDiscoveryStatus.suspended;
    } else {
      status = DeviceDiscoveryStatus.observed(route);
    }
    return identical(_lookup(peer), route)
        ? status
        : DeviceDiscoveryStatus.unknown;
  }

  bool _permitsFallback(
    NodeId peer,
    List<PeerInfo> peers,
    NostrChatSettings config,
  ) => nostrChatPermitted(
    peer,
    peers,
    alongsideRelays: config.alongsideRelays,
    verifiedDevice: (device) => _service.deviceProofAllowed(peer, device),
  );

  Future<bool> _deviceAllowed(NodeId peer) async {
    if (_closed ||
        _service.isAnonymousIdentity ||
        (await _store.getContact(peer))?.status == ContactStatus.blocked) {
      return false;
    }
    return (await _service.isOwnDevice?.call(peer) ?? false) &&
        (await _service.myOtherDevices?.call())?.contains(peer) == true &&
        !_closed;
  }

  NostrChatRoute _route(NodeId peer, NostrChatSettings config) {
    // A code exchanged by physical devices before linking still names
    // those keys after both start under one master. Limit it to address
    // exchange and require current membership on every use.
    final explicitDevice = config.code.startsWith('xvd1.');
    NostrDeviceCode? deviceCode;
    var local = me;
    ({Uint8List incoming, Uint8List outgoing}) labels;
    if (explicitDevice) {
      if (config.groups || !config.endpoints) throw const FormatException();
      local = deviceId;
      deviceCode = NostrDeviceCode.parse(config.code, me, local, peer);
      labels = (incoming: deviceCode.incoming, outgoing: deviceCode.outgoing);
    } else {
      try {
        labels = NostrChatCode.parse(config.code, local, peer);
      } on FormatException {
        if (deviceId == me || peer == me) rethrow;
        local = deviceId;
        labels = NostrChatCode.parse(config.code, local, peer);
      }
    }
    final paired = local != me;
    final urls = const LineSplitter()
        .convert(config.urls)
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toSet();
    if (urls.isEmpty || urls.length > 4) throw const FormatException();
    Future<bool> accepted() async =>
        !_closed &&
        !_service.isAnonymousIdentity &&
        (explicitDevice ||
            (await _store.getContact(peer))?.canMessage == true) &&
        (!paired ||
            (config.endpoints &&
                endpointPolicy != null &&
                await _deviceAllowed(peer))) &&
        !_closed;
    return NostrChatRoute(
      accepted: accepted,
      groups: !paired && config.groups,
      onGroupReply: paired || !config.groups
          ? null
          : (msg) => _service.deliverInbound(msg, waitForReceipts: false),
      onEndpointReply: paired || !config.endpoints || endpointPolicy == null
          ? null
          : (msg) => _service.deliverInbound(msg, waitForReceipts: false),
      deviceCode: deviceCode,
      deviceRoute: paired
          ? (
              identity: me,
              offer: (String body) {
                final verify = _service.onOwnDeviceEndpoints;
                if (_closed || verify == null) return false;
                verify(peer, body);
                return true;
              },
            )
          : null,
      allowEndpoints: config.endpoints && endpointPolicy != null
          ? () async =>
                !_closed &&
                await endpointPolicy!(peer) &&
                !_closed &&
                (!paired || await deviceDiscovery?.call() == true) &&
                !_closed
          : null,
      me: local,
      peer: peer,
      crypto: _transport.mailboxCrypto(),
      incoming: labels.incoming,
      outgoing: labels.outgoing,
      relays: [for (final url in urls) NostrMailRelay(Uri.parse(url), _events)],
      allowed: () async {
        if (!await accepted()) return false;
        final List<PeerInfo> peers;
        try {
          peers = await _transport.mailboxPeers().timeout(
            const Duration(seconds: 2),
          );
        } on Exception {
          // A busy node is not evidence that the fallback is allowed.
          return false;
        }
        return !_closed && _permitsFallback(peer, peers, config);
      },
    );
  }

  String _file(NodeId peer) => 'nostr:peer.v1.${peer.hex}';

  Future<void> _checkpoint(NodeId peer, {bool restore = false}) async {
    final handle = _handle;
    if (handle == null || _service.isAnonymousIdentity) return;
    final route = _routes[peer.hex];
    bool active() => !_closed && _routes[peer.hex] == route;
    if (route == null ||
        route.deviceCode != null ||
        (await _store.getContact(peer))?.canMessage != true ||
        !active()) {
      return;
    }
    NostrCertificateWindow validity(Uint8List bytes) => NostrCertificateWindow(
      _clock.elapsed,
      handle.nostrCheckpointLifetime(peer.bytes, bytes) ?? Duration.zero,
    );
    if (!restore && route.deviceRoute != null && !await route.accepted()) {
      return;
    }
    if (restore) {
      final bytes = await _store.loadFile(_file(peer), maxBytes: 131072);
      if (bytes != null &&
          bytes.isNotEmpty &&
          active() &&
          handle.nostrCheckpoint(peer.bytes, restore: bytes) != null) {
        _saved[peer.hex] = (bytes: bytes, window: validity(bytes));
      }
      return;
    }
    // Resolve through an existing direct session while it is available.
    // Seal locally only. No probe frame goes to the contact or a relay.
    final now = _clock.elapsed;
    var resolved = false;
    final generation = _service.overlayGeneration;
    if (_refreshAfter[peer.hex]?.due(now, generation) ?? true) {
      final admitted = await _transport
          .mailboxPeerAdmitted(peer)
          .timeout(const Duration(seconds: 2));
      if (!active()) return;
      if (admitted) {
        _refreshAfter[peer.hex] = NostrProbeSchedule(generation, now);
        try {
          await route.crypto.seal(
            recipient: peer,
            appId: chatAppIdFor(peer),
            endpointId: veilChatEndpointId,
            data: Uint8List(1),
          );
          if (!active()) return;
          resolved = true;
        } catch (_) {
          // A previous resolution may still be usable.
        }
      }
    }
    if (!active()) return;
    final bytes = handle.nostrCheckpoint(peer.bytes);
    if (bytes == null) return;
    final previous = _saved[peer.hex];
    if (!listEquals(bytes, previous?.bytes)) {
      final window = validity(bytes);
      if (!window.current(_clock.elapsed) && hasCheckpoint(peer)) return;
      await _store.storeFile(_file(peer), bytes);
      if (!active()) return;
      _saved[peer.hex] = (bytes: bytes, window: window);
    }
    final saved = _saved[peer.hex];
    if (resolved && saved != null) {
      _refreshAfter[peer.hex] = NostrProbeSchedule(
        generation,
        now,
        saved.window,
      );
    }
  }

  Future<bool> _restore() async {
    try {
      final raw = await _store.getSetting(_key);
      if (_closed) return false;
      if (raw != null && raw.isNotEmpty) {
        final map = jsonDecode(raw) as Map<String, dynamic>;
        for (final entry in map.entries) {
          final peer = NodeId.fromHex(entry.key);
          final fields = entry.value as List;
          final record = (
            code: fields[0] as String,
            urls: fields[1] as String,
            alongsideRelays:
                (fields.length >= 3 && fields.length <= 5) && fields[2] == true,
            groups:
                (fields.length == 4 || fields.length == 5) && fields[3] == true,
            endpoints: fields.length == 5 && fields[4] == true,
          );
          try {
            _routes[peer.hex] = _route(peer, record);
          } on FormatException {
            // A device-specific secret copied in a restored profile cannot
            // authorize the new physical key. Keep unrelated chats usable.
            if (record.code.startsWith('xvd1.')) continue;
            rethrow;
          }
          _settings[peer.hex] = record;
          try {
            await _checkpoint(peer, restore: true);
          } catch (_) {
            // Missing optional candidates must not disable live delivery.
          }
          if (_closed) return false;
        }
      }
      _schedule();
      return true;
    } catch (_) {
      _routes.clear();
      _settings.clear();
      return false;
    }
  }

  NostrChatRoute? volunteerRoute(NodeId peer) => _lookup(peer);
  NostrChatRoute? _lookup(NodeId peer) => _closed ? null : _routes[peer.hex];

  Future<bool> saveDevice(NodeId peer, NostrChatSettings config) async {
    if (!config.code.startsWith('xvd1.') ||
        !await ready ||
        (_routes.containsKey(peer.hex) && !isDeviceRoute(peer))) {
      return false;
    }
    return _save(peer, config);
  }

  Future<bool> save(NodeId peer, NostrChatSettings? config) async {
    if (config != null &&
        (config.code.startsWith('xvd1.') ||
            !await ready ||
            isDeviceRoute(peer))) {
      return false;
    }
    return _save(peer, config);
  }

  Future<bool> _save(NodeId peer, NostrChatSettings? config) async {
    if (!await ready || _closed || _saving) return false;
    _saving = true;
    try {
      final route = config == null ? null : _route(peer, config);
      if (route?.deviceRoute != null && !await _deviceAllowed(peer)) {
        route?.close();
        return false;
      }
      if (_closed) return false;
      final next = {..._settings}..remove(peer.hex);
      if (config != null) next[peer.hex] = config;
      final raw = jsonEncode({
        for (final e in next.entries)
          e.key: [
            e.value.code,
            e.value.urls,
            if (e.value.alongsideRelays || e.value.groups || e.value.endpoints)
              e.value.alongsideRelays,
            if (e.value.groups || e.value.endpoints) e.value.groups,
            if (e.value.endpoints) true,
          ],
      });
      if (utf8.encode(raw).length > 2048) return false;
      await _store.putSetting(_key, raw);
      if (_closed) return false;
      final previous = _routes.remove(peer.hex);
      if (previous != null) {
        _polling.remove(previous);
        _wake.remove(previous);
        previous.close();
        route?.retainConsumedFrom(previous);
      }
      if (route != null) _routes[peer.hex] = route;
      _settings
        ..clear()
        ..addAll(next);
      _refreshAfter.remove(peer.hex);
      if (route == null) {
        _saved.remove(peer.hex);
        _handle?.nostrCheckpoint(peer.bytes, restore: Uint8List(0));
        await _store.deleteStoredFile(_file(peer));
      } else {
        try {
          await _checkpoint(peer);
        } catch (_) {
          // Live routing still works. Retry the optional cache on the next poll.
        }
      }
      _schedule();
      return true;
    } catch (_) {
      return false;
    } finally {
      _saving = false;
    }
  }

  void _schedule() {
    _timer?.cancel();
    if (_closed || _routes.isEmpty) {
      if (_service.nostrRouteFor == _lookup) _service.nostrRouteFor = null;
      return;
    }
    // Avoid starting periodic peer reads for profiles without Nostr.
    _startPeerObserver?.call();
    _startPeerObserver = null;
    _service.nostrRouteFor = _lookup;
    _poll();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _poll());
  }

  void observePeers(List<PeerInfo> peers) {
    if (_closed) return;
    for (final route in _routes.values) {
      final config = settings(route.peer);
      if (config == null) continue;
      final permitted = _permitsFallback(route.peer, peers, config);
      if (route.observeFallback(permitted)) {
        _wakePoll(route);
      } else if (!permitted) {
        _wake.remove(route);
      }
    }
  }

  // Linked devices do not keep a chat subscription open. A mesh link can
  // return without a change in Veil peers while both devices lack addresses.
  void _deviceLinkChanged(bool connected) {
    if (_closed) return;
    for (final route in _routes.values) {
      if (route.deviceRoute == null) continue;
      if (connected) {
        _wakePoll(route);
      } else {
        route.stopEndpointReplies();
        _wake.remove(route);
      }
    }
  }

  void refreshEndpointPolicy() {
    if (_closed) return;
    for (final route in _routes.values) {
      route.refreshEndpointPolicy();
      // Recheck local membership, P2P, fallback and listener state before
      // opening WSS. A policy notification alone grants no permission.
      if (route.deviceRoute != null) _wakePoll(route);
    }
  }

  void _wakePoll(NostrChatRoute route) {
    if (_polling.contains(route)) {
      _wake.add(route);
    } else {
      _startPoll(route);
    }
  }

  // One poll per configured route. A slow contact must not delay another
  // inbox or accumulate new checkpoint jobs every 30 seconds.
  final _polling = <NostrChatRoute>{};
  final _wake = <NostrChatRoute>{};

  void _startPoll(NostrChatRoute route) {
    if (_polling.add(route)) unawaited(_pollRoute(route));
  }

  void _poll() {
    if (_closed) return;
    for (final route in _routes.values.toList()) {
      route.listenForOffers();
      _startPoll(route);
    }
  }

  Future<void> _pollRoute(NostrChatRoute route) async {
    try {
      try {
        await _checkpoint(route.peer);
      } catch (_) {
        // An unavailable snapshot does not prevent reading sealed mail.
      }
      if (!identical(_lookup(route.peer), route)) return;
      await route.drain(
        (msg) => _service.deliverInbound(msg, waitForReceipts: false),
      );
    } catch (_) {
      // Retry on the next tick without logging contact or relay addresses.
    } finally {
      _polling.remove(route);
      if (_wake.remove(route) && identical(_lookup(route.peer), route)) {
        _startPoll(route);
      }
    }
  }

  void close() {
    _closed = true;
    unawaited(_deviceLink?.cancel());
    _deviceLink = null;
    _timer?.cancel();
    _polling.clear();
    _wake.clear();
    for (final route in _routes.values) {
      route.close();
    }
    if (_service.nostrRouteFor == _lookup) _service.nostrRouteFor = null;
  }
}

/// Device mail carries only signed Yggdrasil offers. Stop contacting its
/// relays immediately when the user changes mode or disables the listener,
/// even if the native stack will not be rebuilt until the next unlock.
Future<bool> canDiscoverDevices(
  Storage store,
  YggdrasilListener? listener, {
  required bool embedded,
}) async {
  if (listener == null || !listener.canAdvertise) return false;
  try {
    return await store.getSetting(yggdrasilSetting) == '1' &&
        (await EmbeddedYggdrasil.readMode(store)).embedded == embedded &&
        await listener.hasLocalAddress();
  } catch (_) {
    return false;
  }
}

final nostrChatsProvider = Provider<NostrChats?>((ref) {
  if (kIsWeb) return null;
  final stack = ref.watch(realStackProvider);
  final transport = stack?.transport;
  if (stack == null || transport is! VeilFlutterTransport) return null;
  final service = ref.watch(messagingServiceProvider);
  if (service.isAnonymousIdentity) return null;
  final events = NostrMailEvents.load();
  if (events == null) return null;
  final handle = stack.ratchetState;
  final store = ref.watch(storageProvider);
  final chats = NostrChats(
    stack.myInvite.nodeId,
    store,
    transport,
    service,
    events,
    handle is FfiRatchetStateHandle ? handle : null,
    endpointPolicy: (peer) =>
        ref.read(p2pPolicyProvider.notifier).allowsMessagingPeer(peer),
    deviceConnectivity: stack.embeddedYggdrasil?.connectivity,
    deviceDiscovery: () => canDiscoverDevices(
      store,
      stack.yggdrasilListener,
      embedded: stack.embeddedYggdrasil != null,
    ),
  );
  chats._startPeerObserver = () {
    ref.listen(peersProvider, (_, next) {
      final peers = next.asData?.value;
      if (peers != null) chats.observePeers(peers);
    }, fireImmediately: true);
  };
  ref.listen(p2pPolicyProvider, (_, _) => chats.refreshEndpointPolicy());
  ref.onDispose(chats.close);
  unawaited(chats.ready);
  return chats;
});
