import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:meta/meta.dart';
import 'package:veil_flutter/veil_ffi.dart';

import '../../core/continuous_elapsed_clock.dart';
import '../../core/ids.dart' show NodeId;
import '../veil_stack.dart'
    show localEndpointPlanFor, registerRuntimeBootstrapPeers;
import '../storage/hidden_volume_storage.dart';
import '../native_libs.dart' show openEnvLib;
import '../transport/bootstrap_invite.dart';
import 'embedded_node.dart';
import 'veil_library.dart';
import 'volunteer_offer.dart';

String _freshIdentity() => EmbeddedNode.mineVolunteerConfig(
  lib: verifiedVeilLibrary(lib: openEnvLib('VEIL_FFI_DYLIB')),
);

/// One unpublished identity. Only the relay can read it, once, at boot.
final class PreparedVolunteer {
  PreparedVolunteer._(this._identity);
  String? _identity;
  final _age = startContinuousElapsedClock();
  static const lifetime = Duration(hours: 1);

  String _take() {
    final identity = _identity;
    _identity = null;
    if (identity == null || _age() >= lifetime) {
      throw StateError('Volunteer preparation expired or consumed');
    }
    return identity;
  }
}

/// The UI sees only the mode and a one-use launch handle, never key text.
final class VolunteerIdentities {
  VolunteerIdentities(this._storage, this._device)
    : _generate = VolunteerRelay._provision;

  @visibleForTesting
  VolunteerIdentities.testing(this._storage, this._device, this._generate);

  final HiddenVolumeStorage _storage;
  final NodeId _device;
  final Future<String> Function() _generate;

  Future<bool?> mode() => _storage.volunteerIdentityMode(_device);

  Future<void> select(bool enabled, bool Function() current) => _storage
      .saveVolunteerIdentity(_device, enabled: enabled, current: current);

  Future<void> replace(
    bool Function() current, {
    void Function()? onCommit,
  }) async {
    final config = await _generate();
    if (!current()) throw StateError('Relay preparation cancelled');
    onCommit?.call();
    await _storage.saveVolunteerIdentity(
      _device,
      enabled: true,
      replacement: config,
      current: current,
    );
  }

  Future<PreparedVolunteer> forStart() async =>
      PreparedVolunteer._(await _storage.loadVolunteerConfig(_device));
}

abstract interface class RelayLease {
  BootstrapInvite get invite;
  bool get stopping;
  Future<void> handover(BootstrapPeerCfg pin);
  Future<void> stop();
}

/// Applying the config can finish before the local IPC listener accepts
/// connections. Retry only the initial handshake on this relay's endpoint.
/// Never abandon an in-flight connect: its caller must close the handle.
@visibleForTesting
Future<T> connectVolunteerIpc<T>({
  required Future<T> Function() connect,
  required bool Function() permitted,
  required Duration Function() remaining,
}) async {
  final elapsed = startContinuousElapsedClock();
  while (true) {
    if (!permitted()) throw StateError('Volunteer permission withdrawn');
    if (remaining() <= Duration.zero ||
        elapsed() >= const Duration(seconds: 5)) {
      throw TimeoutException('Volunteer IPC unavailable during startup');
    }
    try {
      return await connect();
    } on VeilException catch (error) {
      if (error.isClosed) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
}

/// Dedicated, opt-in volunteer. No profile identity, discovery seeds, exit,
/// or mailbox store. Connected peers learn its address and relay role.
final class VolunteerRelay implements RelayLease {
  VolunteerRelay._(
    this._node,
    this._dir,
    this._ipc,
    this._allowed,
    this.invite,
  );
  final String _ipc;
  final bool Function() _allowed;
  final EmbeddedNode _node;
  final Directory _dir;
  @override
  final BootstrapInvite invite;
  VolunteerOffer? _offer;
  // A local profile can connect to its own volunteer even when no
  // other participant can reach it. Require a different authenticated ID.
  Future<VolunteerOffer?> reachableOffer({required NodeId owner}) async {
    bool valid() => !stopping && _allowed() && _offer?.current == true;
    if (!valid()) return null;
    final client = await VeilClient.connect(_ipc);
    try {
      final peers = await client.peers();
      if (valid() &&
          peers.any(
            (p) =>
                p.state == VeilPeerState.active &&
                p.direction == VeilPeerDirection.inbound &&
                NodeId(p.nodeId) != owner,
          )) {
        return _offer;
      }
      return null;
    } finally {
      await client.close();
    }
  }

  Future<void>? _closing;
  @override
  bool get stopping => _closing != null;
  Timer? _timer;
  Timer? _guard;

  /// No listener, relay workspace or invitation exists during preparation.
  static Future<PreparedVolunteer> prepare() async =>
      PreparedVolunteer._(await _provision());

  /// Re-evaluate the owner's consent and power policy after provisioning
  /// and throughout the lease. A disposed profile must return false.
  static Future<VolunteerRelay> start({
    required Directory parent,
    required InternetAddress address,
    required int port,
    required int seconds,
    required bool Function() permitted,
    DynamicLibrary? lib,
    PreparedVolunteer? prepared,
  }) => _start(
    parent: parent,
    address: address,
    prepared: prepared,
    port: port,
    seconds: seconds,
    permitted: permitted,
    lib: lib,
  );

  /// Run the same boot with a public test identity on loopback only.
  @visibleForTesting
  static Future<VolunteerRelay> startFixture({
    required Directory parent,
    required int port,
    required int seconds,
    required String identity,
    required bool Function() permitted,
    required DynamicLibrary lib,
  }) => _start(
    parent: parent,
    address: InternetAddress.loopbackIPv6,
    port: port,
    seconds: seconds,
    permitted: permitted,
    lib: lib,
    fixture: identity,
  );

  // Revoking consent cannot interrupt synchronous native provisioning.
  static bool _provisioning = false;
  static Future<String> _provision() async {
    if (_provisioning) throw StateError('Provisioning already in progress');
    _provisioning = true;
    try {
      return await Isolate.run<String>(_freshIdentity);
    } finally {
      _provisioning = false;
    }
  }

  static Future<VolunteerRelay> _start({
    required Directory parent,
    required InternetAddress address,
    required int port,
    required int seconds,
    required bool Function() permitted,
    String? fixture,
    PreparedVolunteer? prepared,
    DynamicLibrary? lib,
  }) async {
    bool allowed() {
      try {
        return permitted();
      } catch (_) {
        return false;
      }
    }

    if (!allowed()) throw StateError('Volunteer consent required');
    RangeError.checkValueInInterval(seconds, 1, 900, 'seconds');
    RangeError.checkValueInInterval(port, 1, 65535, 'port');
    if (address.isMulticast ||
        address.rawAddress.every((b) => b == 0) ||
        address.address.contains('%')) {
      throw ArgumentError('Choose a specific interface');
    }
    final dl = verifiedVeilLibrary(lib: lib);
    if (!dl.providesSymbol('veil_node_start_volunteer')) {
      throw UnsupportedError('This Veil build lacks volunteer support');
    }
    final identity = fixture ?? prepared?._take() ?? await _provision();
    if (!allowed()) throw StateError('Volunteer permission withdrawn');
    final dir = await parent.createTemp('xv-relay-');
    final plan = localEndpointPlanFor(
      Platform.operatingSystem,
      runtimeDir: dir.path,
    );
    final admin = plan.adminEndpoint(dir.path);
    final ipc = plan.ipcEndpoint(dir.path);
    final transport = Uri(
      scheme: 'tcp',
      host: address.address,
      port: port,
    ).toString();
    EmbeddedNode? node;
    try {
      final config = EmbeddedNode.composeConfig(
        identityToml: identity,
        listenTransport: transport,
        ipcSocket: ipc,
        adminSocket: admin,
        lib: dl,
        useBundledSeeds: false,
        meetingPoints: const [],
        serveDht: true,
      );
      if (!config.contains('[anonymity]') ||
          !config.contains('[session]') ||
          config.contains('[capacity]')) {
        throw StateError('Unexpected volunteer configuration');
      }
      // Match the native volunteer startup configuration. The handshake
      // caps admissions. Full occupancy alone must allow forwarding.
      // Veil's legacy *_kbps limits use KiB/s. 125 KiB/s = 1024 kbit/s.
      const kibPerSecond = 125;
      const sessions = 8;
      const congestionScale = 2 * sessions;
      final forwarding = config
          .replaceFirst('[anonymity]', '''[anonymity]
relay_capable = true
advertised_bps = ${kibPerSecond * 1024}''')
          .replaceFirst('[session]', '''[session]
max_concurrent = $sessions
referral_headroom = 0''');
      final settings =
          '''$forwarding
[capacity]
max_total_sessions = $congestionScale
max_relay_sessions = $congestionScale
max_inbound_bandwidth_kbps = $kibPerSecond
max_outbound_bandwidth_kbps = $kibPerSecond
''';
      if (!allowed()) throw StateError('Volunteer permission withdrawn');
      node = EmbeddedNode.startVolunteer(admin, seconds: seconds, lib: dl);
      final elapsed = startContinuousElapsedClock();
      Duration timeLeft() => Duration(seconds: seconds) - elapsed();
      await node.applyConfigAsync(settings);
      final client = await connectVolunteerIpc(
        connect: () => VeilClient.connect(plan.ipcSocket(dir.path)),
        permitted: allowed,
        remaining: timeLeft,
      );
      final BootstrapInvite identityInvite;
      try {
        if (!allowed()) throw StateError('Volunteer permission withdrawn');
        if (timeLeft() <= Duration.zero) {
          throw TimeoutException('Volunteer lease expired during startup');
        }
        final reply = await client.createBootstrapInvite();
        if (reply.status != CreateBootstrapInviteStatus.ok) {
          throw StateError('No relay invite');
        }
        identityInvite = BootstrapInvite.parse(reply.uri);
      } finally {
        await client.close();
      }
      final remaining = timeLeft();
      if (remaining <= Duration.zero) {
        throw TimeoutException('Volunteer lease expired during startup');
      }
      if (!allowed()) throw StateError('Volunteer permission withdrawn');
      final relay = VolunteerRelay._(
        node,
        dir,
        plan.ipcSocket(dir.path),
        allowed,
        BootstrapInvite(
          publicKey: identityInvite.publicKey,
          algo: identityInvite.algo,
          nonce: identityInvite.nonce,
          transport: transport,
        ),
      );
      // Sign once while the ephemeral identity is in scope. Manual joins
      // must remain available even if this optional capability is absent.
      try {
        relay._offer = VolunteerOffer.issue(
          identity,
          relay.invite,
          remaining,
          dl,
        );
      } catch (_) {}
      // Keep errors on the memoized stop future for the owner's teardown.
      relay._timer = Timer(remaining, () => relay.stop().ignore());
      relay._guard = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!allowed()) relay.stop().ignore();
      });
      return relay;
    } catch (_) {
      if (node == null ||
          await node.stopAsync(budget: const Duration(seconds: 15))) {
        await dir.delete(recursive: true);
      }
      rethrow;
    }
  }

  /// Only called with separate permission. The native node owns retries
  /// until shutdown. Use its ephemeral IPC client, never the profile client.
  @override
  Future<void> handover(BootstrapPeerCfg pin) async {
    if (stopping || !_allowed()) {
      throw StateError('Volunteer permission withdrawn');
    }
    final client = await VeilClient.connect(_ipc);
    try {
      if (stopping || !_allowed()) {
        throw StateError('Volunteer permission withdrawn');
      }
      final registered = await registerRuntimeBootstrapPeers([pin], (
        uri,
      ) async {
        final reply = await client.joinBootstrapUri(uri: uri);
        if (reply.status != JoinBootstrapStatus.ok &&
            reply.status != JoinBootstrapStatus.alreadyRegistered) {
          throw StateError('Relay registration failed');
        }
      });
      if (registered != 1) throw StateError('Relay registration failed');
    } finally {
      await client.close();
    }
  }

  @override
  Future<void> stop() => _closing ??= _stop();

  Future<void> _stop() async {
    _timer?.cancel();
    _guard?.cancel();
    if (!await _node.stopAsync(budget: const Duration(seconds: 15))) {
      throw StateError('Volunteer shutdown did not finish');
    }
    await _dir.delete(recursive: true);
  }
}
