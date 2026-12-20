import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/continuous_elapsed_clock.dart';
import '../core/ids.dart';
import '../data/veil_stack.dart';
import '../data/node/embedded_node.dart' show BootstrapPeerCfg;
import '../data/node/veil_library.dart';
import '../data/node/volunteer_relay.dart';
import '../data/node/volunteer_offer.dart';
import '../data/storage/hidden_volume_storage.dart';
import '../data/transport/bootstrap_invite.dart';
import '../data/transport/veil_flutter_transport.dart';
import 'battery_power.dart';
import 'messaging.dart';
import 'providers.dart';

enum VolunteerPhase {
  idle,
  staging,
  starting,
  preparing,
  running,
  returning,
  stopping,
  power,
  restored,
  expired,
  failed,
  stopFailed,
}

typedef RelayBoot =
    Future<RelayLease> Function(
      InternetAddress address,
      bool Function() permitted,
    );

/// Remembering a key never grants consent to run or publish a relay.
class VolunteerSession extends ChangeNotifier {
  VolunteerSession({
    required this.power,
    required this.regular,
    required this.boot,
    this.prepareBoot,
    this.identities,
    this.savedBoot,
    required this._join,
    this.confirmed,
    required this.delay,
    Duration Function()? elapsed,
  }) : _now = elapsed ?? startContinuousElapsedClock() {
    if (identities != null) unawaited(loadMode());
  }

  final Duration Function() _now;
  final Future<bool> Function() power;
  final Future<BootstrapPeerCfg?> Function() regular;
  bool _handover = false;
  final Future<void> Function(BootstrapInvite) _join;
  final Future<bool> Function(BootstrapInvite)? confirmed;

  bool canShare(VolunteerOffer offer) =>
      !_disposed &&
      _permitted(_epoch) &&
      offer.current &&
      invite?.toUri() == offer.uri;

  Future<VolunteerOffer?> reachableOffer(NodeId owner) async {
    final relay = _lease;
    if (relay is! VolunteerRelay || invite == null || !_permitted(_epoch)) {
      return null;
    }
    final offer = await relay.reachableOffer(owner: owner);
    return offer != null && canShare(offer) ? offer : null;
  }

  Future<bool> joinOffer(VolunteerOffer offer) async {
    final target = parseVolunteer(offer.uri);
    if (target == null || !offer.current) {
      throw StateError('Expired or invalid offer');
    }
    return _joinAndConfirm(target, offer);
  }

  /// Registration schedules retries. Report success only when this specific
  /// peer has authenticated and advertised the relay capability.
  Future<bool> join(BootstrapInvite peer) => _joinAndConfirm(peer, null);

  Future<bool> _joinAndConfirm(
    BootstrapInvite peer,
    VolunteerOffer? offer,
  ) async {
    bool current() => !_disposed && (offer?.current ?? true);
    if (!current() || parseVolunteer(peer.toUri()) == null) {
      throw StateError('Volunteer route unavailable');
    }
    await _join(peer);
    final check = confirmed;
    if (check == null) return false;
    final deadline = _now() + const Duration(seconds: 8);
    while (current() && _now() < deadline) {
      try {
        final active = await check(peer).timeout(const Duration(seconds: 2));
        if (active) return current();
      } on TimeoutException {
        // Retry while the status window is open.
      } on StateError {
        return false;
      } on Exception {
        // A failed status query does not undo registration.
        return false;
      }
      if (!current()) return false;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return false;
  }

  // The native node retries registered routes until shutdown. Allow only
  // one manually chosen bridge per lease, independent of regular handover.
  bool _bridgeReserved = false;
  bool canBridge(BootstrapInvite peer) {
    final local = invite;
    return local != null &&
        !_bridgeReserved &&
        _permitted(_epoch) &&
        local.nodeId != peer.nodeId &&
        local.transport != peer.transport &&
        parseVolunteer(peer.toUri()) != null;
  }

  Future<void> bridge(BootstrapInvite peer) async {
    if (!canBridge(peer)) throw StateError('Volunteer bridge unavailable');
    final lease = _lease!;
    final epoch = _epoch;
    final pin = BootstrapPeerCfg(
      transport: peer.transport!,
      publicKey: base64.encode(peer.publicKey),
      nonce: base64.encode(peer.nonce),
    );
    _bridgeReserved = true;
    notifyListeners();
    try {
      await lease.handover(pin);
      if (!_permitted(epoch) || lease.stopping) {
        throw StateError('Volunteer lease ended');
      }
    } catch (_) {
      if (_current(epoch)) {
        _bridgeReserved = false;
        notifyListeners();
      }
      rethrow;
    }
  }

  final VolunteerIdentities? identities;
  final RelayBoot? savedBoot;
  bool _saving = false;
  bool get committing => _saving && _phase == VolunteerPhase.staging;
  bool _modeFailed = false;
  bool get modeFailed => _modeFailed;
  bool? _mode;
  bool get reusable => _mode == true;
  bool get hasSaved => _mode != null;

  Future<void> loadMode() async {
    if (_disposed || _saving || active || identities == null) return;
    _saving = true;
    try {
      _mode = await identities!.mode();
      _modeFailed = false;
    } catch (_) {
      _modeFailed = true;
    } finally {
      _saving = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> selectReusable(bool enabled) async {
    if (!canStart || !hasSaved || enabled == reusable) return;
    _saving = true;
    notifyListeners();
    try {
      await identities!.select(enabled, () => !_disposed);
      if (_disposed) return;
      _mode = enabled;
      discardPreparation();
      _update(VolunteerPhase.idle);
    } catch (_) {
      _update(VolunteerPhase.failed);
    } finally {
      _saving = false;
      if (!_disposed) notifyListeners();
    }
  }

  final RelayBoot boot;
  final Future<RelayBoot> Function()? prepareBoot;
  RelayBoot? _preparedBoot;
  Timer? _expires;
  Duration? _preparedAt;
  bool get prepared =>
      _preparedBoot != null &&
      _now() - _preparedAt! < PreparedVolunteer.lifetime;
  bool get canPrepare =>
      canStart && !reusable && !prepared && prepareBoot != null;

  void discardPreparation() {
    _expires?.cancel();
    _expires = null;
    if (_preparedBoot == null) return;
    _preparedAt = null;
    _preparedBoot = null;
    if (!_disposed) notifyListeners();
  }

  /// Preparation has its own consent and never binds a socket. It can run
  /// while the normal network is healthy. Start checks the network again.
  Future<void> prepare() => _prepare(save: false);

  Future<void> createReusable() => _prepare(save: true);

  Future<void> _prepare({required bool save}) async {
    if (save
        ? !canStart || identities == null || savedBoot == null
        : !canPrepare) {
      return;
    }
    final epoch = ++_epoch;
    _poweredAt = null;
    _update(VolunteerPhase.staging);
    await _check(epoch);
    if (!_permitted(epoch)) {
      if (_current(epoch)) await stop(VolunteerPhase.power);
      return;
    }
    _monitor(epoch);
    try {
      if (save) {
        // Once the key has been generated, do not offer cancellation of
        // an atomic storage commit that may already have reached the vault.
        try {
          await identities!.replace(
            () => _permitted(epoch),
            onCommit: () {
              _saving = true;
              _timer?.cancel();
              notifyListeners();
            },
          );
        } finally {
          if (_current(epoch)) _saving = false;
        }
        if (!_current(epoch)) return;
        ++_epoch;
        _timer?.cancel();
        _checking = false;
        _mode = true;
        discardPreparation();
        _update(VolunteerPhase.idle);
        return;
      }
      final ready = await prepareBoot!();
      if (!_permitted(epoch)) {
        if (_current(epoch)) await stop(VolunteerPhase.power);
        return;
      }
      ++_epoch;
      _timer?.cancel();
      _checking = false;
      _preparedAt = _now();
      _preparedBoot = ready;
      _expires = Timer(PreparedVolunteer.lifetime, discardPreparation);
      _update(VolunteerPhase.idle);
    } catch (_) {
      if (_current(epoch)) await stop(VolunteerPhase.failed);
    }
  }

  void _monitor(int epoch) {
    _timer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => unawaited(_check(epoch)),
    );
  }

  final Duration delay;
  VolunteerPhase _phase = VolunteerPhase.idle;
  VolunteerPhase get phase => _phase;
  RelayLease? _lease;
  Timer? _timer;
  bool _disposed = false;
  bool _checking = false;
  int _epoch = 0;
  Duration? _poweredAt;
  Duration? _returnedAt;
  bool get active => switch (_phase) {
    VolunteerPhase.staging ||
    VolunteerPhase.starting ||
    VolunteerPhase.preparing ||
    VolunteerPhase.running ||
    VolunteerPhase.returning => true,
    _ => false,
  };
  bool get canStart =>
      !_disposed &&
      !_saving &&
      !_modeFailed &&
      !active &&
      _phase != VolunteerPhase.stopping &&
      _phase != VolunteerPhase.stopFailed;
  BootstrapInvite? get invite =>
      _phase == VolunteerPhase.running &&
          _permitted(_epoch) &&
          _lease?.stopping == false
      ? _lease!.invite
      : null;
  void _update(VolunteerPhase next) {
    if (_disposed || next == _phase) return;
    _phase = next;
    notifyListeners();
  }

  bool _current(int epoch) => !_disposed && epoch == _epoch && active;
  bool _permitted(int epoch) =>
      _current(epoch) &&
      _poweredAt != null &&
      _now() - _poweredAt! < const Duration(seconds: 15);

  Future<void> start(InternetAddress address, {bool handover = false}) async {
    if (!canStart) return;
    final epoch = ++_epoch;
    final usePrepared = !reusable && prepared;
    _handover = handover;
    _bridgeReserved = false;
    _poweredAt = null;
    _returnedAt = null;
    _update(
      usePrepared || reusable
          ? VolunteerPhase.starting
          : VolunteerPhase.preparing,
    );
    await _check(epoch);
    if (!_permitted(epoch)) {
      if (_current(epoch)) await stop(VolunteerPhase.power);
      return;
    }
    _monitor(epoch);
    try {
      // Spread starts when several devices notice the same outage.
      await Future<void>.delayed(delay);
      if (!_permitted(epoch)) {
        if (_current(epoch)) await stop(VolunteerPhase.power);
        return;
      }
      if (usePrepared && !prepared) {
        discardPreparation();
        throw StateError('Preparation expired');
      }
      final launch = reusable
          ? savedBoot
          : usePrepared
          ? _preparedBoot
          : boot;
      if (launch == null) throw StateError('Preparation expired');
      if (usePrepared) discardPreparation();
      if (!_permitted(epoch)) {
        if (_current(epoch)) await stop(VolunteerPhase.power);
        return;
      }
      final lease = await launch(address, () => _permitted(epoch));
      if (!_permitted(epoch)) {
        if (_current(epoch)) await stop(VolunteerPhase.power);
        await lease.stop();
        return;
      }
      _lease = lease;
      _update(VolunteerPhase.running);
    } catch (_) {
      if (_current(epoch)) await stop(VolunteerPhase.failed);
    }
  }

  Future<void> _check(int epoch) async {
    if (!_current(epoch) || _checking) return;
    _checking = true;
    try {
      // The one-second native lease guard can run before this monitor
      // resumes. A stale sample must report the same reason in either order.
      if (_poweredAt != null && !_permitted(epoch)) {
        await stop(VolunteerPhase.power);
        return;
      }
      if (_lease?.stopping == true) {
        await stop(VolunteerPhase.expired);
        return;
      }
      final sampledAt = _now();
      bool plugged;
      try {
        plugged = await power().timeout(const Duration(seconds: 2));
      } catch (_) {
        plugged = false;
      }
      if (!_current(epoch)) return;
      if (!plugged || _now() - sampledAt >= const Duration(seconds: 2)) {
        await stop(VolunteerPhase.power);
        return;
      }
      // Time asleep cannot count towards a stable return.
      if (_poweredAt != null && !_permitted(epoch)) {
        await stop(VolunteerPhase.power);
        return;
      }
      _poweredAt = sampledAt;
      if (_phase == VolunteerPhase.staging) return;
      BootstrapPeerCfg? online;
      try {
        online = await regular().timeout(const Duration(seconds: 2));
      } catch (_) {
        if (!_current(epoch)) return;
        if (_lease == null) {
          await stop(VolunteerPhase.failed);
          return;
        }
        online = null;
      }
      if (!_current(epoch)) return;
      if (!_permitted(epoch)) {
        await stop(VolunteerPhase.power);
        return;
      }
      if (online == null) {
        _returnedAt = null;
        if (_lease != null) _update(VolunteerPhase.running);
        return;
      }
      _returnedAt ??= _now();
      if (_lease == null ||
          _now() - _returnedAt! >= const Duration(seconds: 30)) {
        await stop(VolunteerPhase.restored);
      } else {
        if (_handover) {
          // One pinned destination per lease. A failed bridge must never
          // postpone shutdown, block power checks or trigger more dials.
          _handover = false;
          _lease!.handover(online).ignore();
        }
        _update(VolunteerPhase.returning);
      }
    } finally {
      if (epoch == _epoch) _checking = false;
    }
  }

  Future<void> stop([VolunteerPhase reason = VolunteerPhase.idle]) async {
    if (!active || committing) return;
    ++_epoch;
    _timer?.cancel();
    _checking = false;
    final lease = _lease;
    _lease = null;
    _update(VolunteerPhase.stopping);
    try {
      await lease?.stop();
      _update(reason);
    } catch (_) {
      _update(VolunteerPhase.stopFailed);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    discardPreparation();
    unawaited(stop());
    super.dispose();
  }
}

final volunteerSessionProvider = Provider<VolunteerSession?>((ref) {
  if (kIsWeb) return null;
  if (ref.watch(activeIdentityProvider) == null) return null;
  final stack = ref.watch(realStackProvider);
  if (stack == null ||
      stack.transport is! VeilFlutterTransport ||
      ref.watch(messagingServiceProvider).isAnonymousIdentity) {
    return null;
  }
  try {
    return _session(ref, stack);
  } catch (_) {
    return null;
  }
});

VolunteerSession? _session(Ref ref, RealVeilStack stack) {
  final lib = verifiedVeilLibrary();
  if (!lib.providesSymbol('veil_node_start_volunteer') ||
      !lib.providesSymbol('veil_config_init_volunteer')) {
    return null;
  }
  RelayBoot bootWith(PreparedVolunteer? prepared) =>
      (address, permitted) async {
        final reservation = await ServerSocket.bind(address, 0);
        final port = reservation.port;
        await reservation.close();
        return VolunteerRelay.start(
          parent: Directory.systemTemp,
          address: address,
          port: port,
          seconds: 900,
          prepared: prepared,
          permitted: permitted,
          lib: lib,
        );
      };
  final storage = ref.watch(storageProvider);
  final identities = storage is HiddenVolumeStorage
      ? VolunteerIdentities(
          storage,
          (stack.transport as VeilFlutterTransport).deviceNodeId,
        )
      : null;
  final session = VolunteerSession(
    identities: identities,
    savedBoot: identities == null
        ? null
        : (address, permitted) async {
            final ready = await identities.forStart();
            if (!permitted()) throw StateError('Relay permission withdrawn');
            return bootWith(ready)(address, permitted);
          },
    power: hasVolunteerPower,
    regular: stack.onlineRegularRelay,
    join: stack.joinVolunteer,
    confirmed: (target) async => (await stack.transport.peers()).any(
      (peer) =>
          peer.isActive &&
          peer.relayCapable == true &&
          peer.nodeId == target.nodeId,
    ),
    delay: Duration(seconds: 1 + Random.secure().nextInt(5)),
    boot: bootWith(null),
    prepareBoot: () async => bootWith(await VolunteerRelay.prepare()),
  );
  ref.onDispose(session.dispose);
  return session;
}

bool _usable(InternetAddress ip) {
  final bytes = ip.rawAddress;
  if (ip.isLoopback ||
      ip.isLinkLocal ||
      ip.isMulticast ||
      ip.address.contains('%')) {
    return false;
  }
  if (bytes.length == 4) return bytes.first > 0 && bytes.first < 224;
  return bytes.take(12).any((b) => b != 0) &&
      !(bytes.take(10).every((b) => b == 0) &&
          bytes[10] == 255 &&
          bytes[11] == 255);
}

Future<List<InternetAddress>> volunteerAddresses() async {
  final interfaces = await NetworkInterface.list();
  final addresses = {
    for (final interface in interfaces)
      for (final ip in interface.addresses)
        if (_usable(ip)) ip.address: ip,
  }.values.toList();
  int rank(InternetAddress ip) => ip.rawAddress.length == 4
      ? 1
      : ip.rawAddress.first == 2
      ? 0
      : 2;
  addresses.sort((a, b) => rank(a).compareTo(rank(b)));
  return addresses;
}

BootstrapInvite? parseVolunteer(String text) {
  try {
    final peer = BootstrapInvite.parse(text);
    if (peer.toUri() != text.trim() ||
        peer.algo != 'ed25519' ||
        peer.publicKey.length != 32 ||
        peer.nonce.length != 4 ||
        peer.transport == null) {
      return null;
    }
    final uri = Uri.parse(peer.transport!);
    final ip = InternetAddress.tryParse(uri.host);
    if (ip == null ||
        !_usable(ip) ||
        uri.port < 1 ||
        uri.port > 65535 ||
        Uri(scheme: 'tcp', host: ip.address, port: uri.port).toString() !=
            peer.transport) {
      return null;
    }
    return peer;
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
}
