import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

import '../../core/ids.dart';
import '../../core/secret_wipe.dart';
import '../../domain/p2p_policy.dart';
import '../storage/storage.dart';
import '../transport/bootstrap_invite.dart';
import '../transport/veil_transport.dart' show NetworkAttachment;
import 'mesh_dht.dart';
import 'mesh_worker_stub.dart' if (dart.library.ui) 'mesh_worker_flutter.dart';
import 'yggdrasil.dart';
import 'yggdrasil_peers.dart';

const yggdrasilSystemOnlySetting = 'p2p.yggdrasil.systemOnly.v1';

/// A dedicated child keeps the native runtime and its key inside a profile's
/// lifetime. Never take the executable path from a chat, setting or PATH.
final class EmbeddedYggdrasil {
  EmbeddedYggdrasil._(this._child, this._lines, this._profile);

  final Process _child;
  final StreamIterator<String> _lines;
  final Storage _profile;
  late final String publicKey;
  late final YggdrasilListener listener;
  bool _exited = false;
  bool _connected = false;
  final _connectivity = StreamController<bool>.broadcast();
  Stream<bool> get connectivity => _connectivity.stream;

  void _updateLink(bool connected) {
    if (_connectivity.isClosed || _connected == connected) return;
    _connected = connected;
    _connectivity.add(connected);
  }

  StreamSubscription<NetworkAttachment>? _network;
  int _networkRevision = 0;

  /// Wake only the configured neighbour after Veil dispatches a network
  /// change. A newer outage supersedes a wake queued behind provisioning.
  void watchNetwork(Stream<NetworkAttachment> changes) {
    if (_uplink.isEmpty || !running || _network != null) return;
    _network = changes.listen((attachment) {
      final revision = ++_networkRevision;
      if (attachment == NetworkAttachment.offline) return;
      _tail = _tail.then((_) async {
        if (revision != _networkRevision ||
            !await _enabled() ||
            revision != _networkRevision) {
          return;
        }
        try {
          _child.stdin.add(Uint8List(35)..[32] = 4);
          await _child.stdin.flush();
          if (!await _lines.moveNext().timeout(const Duration(seconds: 10))) {
            throw StateError('Worker stopped');
          }
          // Older workers reject the hint and retain their normal backoff.
          if (_lines.current != 'RETRY 0' && _lines.current != 'REJECT 0') {
            throw StateError('Unexpected network reply');
          }
        } catch (_) {
          await close();
        }
      });
    });
  }

  Future<void>? _closing;
  late final int _localPort;
  late final NodeId _device;
  final _owners = <String, NodeId>{};
  final _routes = <String, ({NodeId device, int? dialPort})>{};
  // Only locally created, key-pinned listeners may be reused on reconnect.
  final _listeners = <String, ({NodeId device, int port})>{};
  final _pending = <String>{};
  Future<void> _tail = Future.value();

  /// Called exactly once, with the device identity from the running daemon.
  void bindDevice(NodeId device) {
    _device = device;
  }

  // The host-side inbound listener is shared. Only attribute its sessions
  // to a mesh peer when the authenticated Veil device also matches.
  String describeTransport(NodeId device, String transport) {
    for (final entry in _routes.entries) {
      final route = entry.value;
      if (device == route.device &&
          transport == 'tcp://[::1]:${route.dialPort ?? _localPort}') {
        return entry.key;
      }
    }
    return transport;
  }

  bool get running => !_exited && _closing == null;
  @visibleForTesting
  int get pid => _child.pid;

  // The ordinary worker rejects this stand-only aggregate status query.
  @visibleForTesting
  Future<String> probeForTest() {
    final result = _tail.then((_) async {
      if (const bool.fromEnvironment('dart.vm.product') || !running) {
        throw StateError('Probe unavailable');
      }
      _child.stdin.add(Uint8List(35)..[32] = 5);
      await _child.stdin.flush();
      final fields = await _reply('STATUS', 9);
      if (!{'first', 'same', 'absent', 'changed'}.contains(fields[1])) {
        throw StateError('Invalid path state');
      }
      final age = fields[2] == 'absent' ? null : double.parse(fields[2]);
      final counts = fields.skip(3).map(int.parse).toList();
      return 'path=${fields[1]} age=$age tx=${counts[0]} rx=${counts[1]} '
          'submitted=${counts[2]} accepted=${counts[3]} '
          'lookup_targets=${counts[4]} depth=${counts[5]}';
    });
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  static Future<String?> bundledWorker() async {
    if (!configured) return null;
    if (Platform.isMacOS) return workerInBundle(Platform.resolvedExecutable);
    if (Platform.isLinux) {
      return linuxWorkerInBundle(Platform.resolvedExecutable);
    }
    if (Platform.isWindows) {
      return windowsWorkerInBundle(Platform.resolvedExecutable);
    }
    if (!Platform.isAndroid) return null;
    // The package manager owns the executable. Never copy it to a writable
    // profile directory or accept a path supplied by a peer.
    try {
      return await androidMeshWorker().timeout(const Duration(seconds: 2));
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  static String? linuxWorkerInBundle(String executable) {
    if (!p.isAbsolute(executable) || p.basename(executable) != 'xveil') {
      return null;
    }
    final worker = p.join(p.dirname(executable), 'xveil-yggdrasil');
    if (FileSystemEntity.typeSync(worker, followLinks: false) !=
        FileSystemEntityType.file) {
      return null;
    }
    final mode = FileStat.statSync(worker).mode;
    // Require an executable with no special bits or group/other writes.
    return mode & 0x49 != 0 && mode & 0xe12 == 0 ? worker : null;
  }

  @visibleForTesting
  static String? windowsWorkerInBundle(String executable) {
    if (!p.isAbsolute(executable) ||
        p.basename(executable).toLowerCase() != 'xveil.exe') {
      return null;
    }
    final worker = p.join(p.dirname(executable), 'xveil-yggdrasil.exe');
    if (FileSystemEntity.typeSync(worker, followLinks: false) !=
        FileSystemEntityType.file) {
      return null;
    }
    return worker;
  }

  @visibleForTesting
  static String? workerInBundle(String executable) {
    if (!p.isAbsolute(executable)) return null;
    final mac = p.dirname(executable);
    final contents = p.dirname(mac);
    if (p.basename(mac) != 'MacOS' ||
        p.basename(contents) != 'Contents' ||
        !p.dirname(contents).endsWith('.app')) {
      return null;
    }
    final helpers = p.join(contents, 'Helpers');
    final path = p.join(helpers, 'xveil-yggdrasil');
    if (FileSystemEntity.typeSync(helpers, followLinks: false) !=
            FileSystemEntityType.directory ||
        FileSystemEntity.typeSync(path, followLinks: false) !=
            FileSystemEntityType.file) {
      return null;
    }
    return path;
  }

  /// Legacy installations have only the system interface. Once an embedded
  /// identity exists, losing its worker must not expose the host's address.
  static Future<String?> systemPermission(
    Storage profile, {
    required bool workerPresent,
  }) async {
    if (await profile.getSetting(yggdrasilSetting) != '1' ||
        !await _p2pEnabled(profile)) {
      return null;
    }
    final system = await profile.getSetting(yggdrasilSystemOnlySetting);
    if (system == '1') return '1';
    if (system != null) return null;
    if (_uplink.isNotEmpty ||
        workerPresent ||
        await profile.getSetting(_seedKey) != null) {
      return null;
    }
    return '1';
  }

  // 'auto' selects open neighbour discovery. A fixed pin isolates test builds
  // from public discovery. No chat or invitation can choose an uplink.
  static bool get automatic => _uplink == 'auto';
  static const _uplink = String.fromEnvironment('XVEIL_YGG_UPLINK');
  static bool get configured => _uplink.isNotEmpty;

  static Future<({bool embedded, bool choice})> readMode(
    Storage profile,
  ) async {
    final system = await profile.getSetting(yggdrasilSystemOnlySetting);
    if (system != null && system != '1' && system != '0') {
      throw StateError('Invalid Yggdrasil mode');
    }
    // Only a profile that already used the legacy listener may keep it
    // without an explicit mode. A missing helper is never a first-run opt-in.
    final legacy =
        system == null &&
        !configured &&
        await profile.getSetting(yggdrasilSetting) == '1' &&
        await profile.getSetting(_seedKey) == null;
    return (embedded: !legacy && system != '1', choice: !legacy);
  }

  static const _seedKey = 'node.yggdrasil.seed.v1';

  static Future<bool> _permitted(Storage profile) async {
    if (await profile.getSetting(yggdrasilSetting) != '1') return false;
    final system = await profile.getSetting(yggdrasilSystemOnlySetting);
    if (system != null && system != '0') return false;
    return _p2pEnabled(profile);
  }

  static Future<bool> _p2pEnabled(Storage profile) async {
    final policy = await profile.getSetting(kP2PGlobalPolicySettingKey);
    return policy == null ||
        P2PGlobalPolicy.values.any(
          (p) => p != P2PGlobalPolicy.denied && p.name == policy,
        );
  }

  static Future<EmbeddedYggdrasil?> start({
    required Storage profile,
    required bool anonymous,
    required bool lanListen,
    required String? executable,
    bool allowMainline = false,
    List<DhtEndpoint> mainlineSeeds = const [],
    Future<int> Function(int)? inboundPortForTest,
  }) async {
    // Guard the launch itself, including callers that supply a path instead
    // of going through the normal bundle lookup. Never create a seed on iOS.
    if (Platform.isIOS) return null;
    if (anonymous ||
        !lanListen ||
        executable == null ||
        !p.isAbsolute(executable)) {
      return null;
    }
    EmbeddedYggdrasil? worker;
    Uint8List? seed;
    try {
      // Only PackageManager's read-only worker is executable on Android.
      // A missing channel, stale APK path or test override must fail closed.
      if (Platform.isAndroid && executable != await bundledWorker()) {
        return null;
      }
      if (await FileSystemEntity.type(executable, followLinks: false) !=
              FileSystemEntityType.file ||
          !await _permitted(profile)) {
        return null;
      }
      final preferences = automatic
          ? await MeshPreferences.read(profile)
          : null;
      const key = _seedKey;
      final saved = await profile.getSetting(key);
      if (saved == null) {
        final rng = Random.secure();
        seed = Uint8List(32);
        for (var i = 0; i < seed.length; i++) {
          seed[i] = rng.nextInt(256);
        }
        final encoded = base64Encode(seed);
        await profile.putSetting(key, encoded);
        if (await profile.getSetting(key) != encoded) return null;
      } else {
        if (saved.length != 44) return null;
        seed = base64Decode(saved);
        if (seed.length != 32 || base64Encode(seed) != saved) return null;
      }
      final local = await ServerSocket.bind(
        InternetAddress.loopbackIPv6,
        0,
        v6Only: true,
      );
      final port = local.port;
      await local.close();
      if (port < 1024 || port >= 65535) return null;
      // Windows needs SystemRoot for reliable process and socket startup.
      // Keep the rest of the parent's environment out of the worker.
      final environment = <String, String>{};
      if (Platform.isWindows) {
        final root = Platform.environment['SystemRoot'];
        if (root == null || root.isEmpty) return null;
        environment['SystemRoot'] = root;
      }
      final child = await Process.start(
        executable,
        [if (_uplink.isNotEmpty) _uplink],
        environment: environment,
        includeParentEnvironment: false,
      );
      final lines = StreamIterator(
        child.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      );
      worker = EmbeddedYggdrasil._(child, lines, profile);

      unawaited(child.stdin.done.catchError((Object _) {}));
      final owner = worker;
      child.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(
            (line) {
              if (_uplink.isEmpty || !owner.running) return;
              if (line == 'UPLINK 1') owner._updateLink(true);
              if (line == 'UPLINK 0') owner._updateLink(false);
            },
            onError: (Object _) => owner._updateLink(false),
            onDone: () => owner._updateLink(false),
          );
      unawaited(
        child.exitCode.then((_) {
          owner._exited = true;
          owner._discovery?.close();
          owner._updateLink(false);
          unawaited(owner._connectivity.close());
        }),
      );
      final inbound =
          const bool.fromEnvironment('dart.vm.product') ||
              inboundPortForTest == null
          ? port
          : await inboundPortForTest(port);
      child.stdin.add(seed);
      child.stdin.add([inbound >> 8, inbound & 255]);
      await child.stdin.flush();
      final fields = await worker._reply('XVEIL4', 3);
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(fields[1]) ||
          yggdrasilHost(fields[2]) != fields[2] ||
          !await worker._enabled()) {
        throw StateError('Embedded Yggdrasil startup rejected');
      }
      worker.publicKey = fields[1];
      worker._localPort = port;
      worker.listener = YggdrasilListener.embedded(
        fields[2],
        port,
        () =>
            owner.running &&
            (_uplink.isNotEmpty ? owner._connected : owner._routes.isNotEmpty),
      );
      if (preferences != null) {
        final directory = MeshDiscovery(
          profile,
          preferences,
          allowMainline,
          seeds: mainlineSeeds,
        );
        owner._discovery = directory;
        unawaited(owner._rotate(directory));
      }
      return worker;
    } catch (_) {
      await worker?.close();
      return null;
    } finally {
      wipeSecretBytes(seed);
    }
  }

  MeshDiscovery? _discovery;
  Timer? _sleepTimer;
  Completer<void>? _sleep;

  Future<void> _delay(int seconds) async {
    if (!running) return;
    final wake = Completer<void>();
    _sleep = wake;
    _sleepTimer = Timer(Duration(seconds: seconds), () => wake.complete());
    await wake.future;
    _sleep = null;
  }

  // Learn the first pin from the Yggdrasil protocol, never from a DHT
  // response. Only persist it after the normal pinned link comes up.
  Future<MeshPeer?> _resolve(MeshPeer peer) {
    if (peer.key.isNotEmpty) return Future.value(peer);
    final result = _tail.then<MeshPeer?>((_) async {
      if (!await _enabled() || _connected) return null;
      _child.stdin.add(peer.record());
      await _child.stdin.flush();
      if (!await _lines.moveNext().timeout(const Duration(seconds: 6))) {
        throw StateError('Worker stopped');
      }
      final line = _lines.current;
      if (line == 'REJECT 0') return null;
      if (!line.startsWith('KEY ')) {
        throw StateError('Unexpected neighbour response');
      }
      return MeshPeer.parse('${peer.endpoint}#${line.substring(4)}');
    });
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<bool> _select(MeshPeer peer) {
    final result = _tail.then((_) async {
      if (!await _enabled() || _connected) return false;
      _child.stdin.add(peer.record());
      await _child.stdin.flush();
      if (!await _lines.moveNext().timeout(const Duration(seconds: 10))) {
        throw StateError('Worker stopped');
      }
      if (_lines.current == 'REJECT 0') return false;
      if (_lines.current != 'PEER 0') {
        throw StateError('Unexpected neighbour response');
      }
      return true;
    });
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<void> _rotate(MeshDiscovery directory) async {
    try {
      while (await _enabled()) {
        await for (final entry in directory.candidates()) {
          final candidate = await _resolve(entry);
          if (candidate == null) continue;
          if (!await _enabled()) return;
          if (!_connected && await _select(candidate)) {
            for (var i = 0; i < 8 && !_connected && running; i++) {
              await _delay(1);
            }
            if (_connected && running) {
              try {
                await directory.remember(candidate);
              } catch (_) {
                /* Optional cache. */
              }
            }
          }
          // Do not rotate on a short interruption. Keep the existing
          // reconnect loop while a network interface is changing.
          while (_connected && running) {
            await _delay(3);
            if (!_connected && running) await _delay(8);
          }
          if (!running) return;
        }
        if (running) await _delay(30);
      }
    } catch (_) {
      if (running) await close();
    } finally {
      directory.close();
    }
  }

  Future<bool> _enabled() async {
    if (!running) return false;
    try {
      if (await _permitted(_profile)) return running;
    } catch (_) {
      // Reading the current policy failed. Retire the existing link too.
    }
    await close();
    return false;
  }

  Future<List<String>> _reply(String expected, int count) async {
    if (await _lines.moveNext().timeout(const Duration(seconds: 10))) {
      final fields = _lines.current.split(' ');
      if (fields.length == count && fields.first == expected) return fields;
    }
    throw StateError('Embedded Yggdrasil unavailable');
  }

  // One response per record on this pipe. Serialize just provisioning;
  // all established streams continue to run independently.
  Future<int> _attach(EmbeddedYggdrasil other, int? linkPort) {
    final result = _tail.then((_) => _configure(other, linkPort));
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<int> _configure(EmbeddedYggdrasil other, int? linkPort) async {
    if (!await _enabled() || !await other._enabled()) {
      throw StateError('Mesh disabled');
    }
    final record = Uint8List(35)
      ..setRange(0, 32, NodeId.fromHex(other.publicKey).bytes);
    final dial = linkPort != null;
    ByteData.sublistView(record)
      ..setUint8(32, dial ? 1 : 0)
      ..setUint16(33, linkPort ?? 0);
    return await _exchange(record, dial: dial) ?? 0;
  }

  /// Called only after device signature, freshness and consent checks.
  Future<void> acceptSignedEndpoint(
    BootstrapInvite invite,
    NodeId owner,
    Future<bool> Function() allowed,
  ) {
    final work = _tail.then((_) async {
      final target = invite.transport;
      if (_uplink.isEmpty ||
          target == null ||
          !isCanonicalYggdrasilEndpoint(target) ||
          Uri.parse(target).port != 9000 ||
          target == listener.transport ||
          invite.nodeId == _device ||
          _routes.containsKey(target) ||
          _routes.values.any((r) => r.device == invite.nodeId) ||
          _routes.length >= 32 ||
          !await _enabled() ||
          !await allowed()) {
        return;
      }
      final record = Uint8List(35)
        ..setRange(0, 16, InternetAddress(Uri.parse(target).host).rawAddress);
      ByteData.sublistView(record)
        ..setUint8(32, 2)
        ..setUint16(33, 9000);
      final port = await _exchange(record);
      if (port == null) return;
      try {
        if (await allowed()) {
          _owners[target] = owner;
          _routes[target] = (
            device: invite.nodeId,
            dialPort: port == 0 ? null : port,
          );
          return;
        }
      } finally {
        if (!_routes.containsKey(target)) await _revoke(target);
      }
    });
    _tail = work.then<void>((_) {}, onError: (Object _) {});
    return work;
  }

  Future<void> _revoke(String target) async {
    _routes.remove(target);
    _owners.remove(target);
    if (!running) return;
    final record = Uint8List(35)
      ..setRange(0, 16, InternetAddress(Uri.parse(target).host).rawAddress)
      ..[32] = 3;
    try {
      _child.stdin.add(record);
      await _child.stdin.flush();
      if ((await _reply('CLOSED', 2)).last != '0') await close();
    } catch (_) {
      await close();
    }
  }

  /// A signed device removal retires the physical key even if the
  /// authenticated envelope was attributed to the shared identity.
  Future<void> revokeDevice(NodeId device) {
    final work = _tail.then((_) async {
      for (final entry in _routes.entries.toList()) {
        if (entry.value.device == device) await _revoke(entry.key);
      }
    });
    _tail = work.then<void>((_) {}, onError: (Object _) {});
    return work;
  }

  /// Serialize policy changes with offers, including a change while the
  /// native process is still opening a stream. Retire only affected devices.
  Future<void> recheck(Future<bool> Function(NodeId) allowed, {NodeId? peer}) {
    if (_uplink.isEmpty || !running) return Future.value();
    final work = _tail.then((_) async {
      final targets = await Future.wait([
        for (final entry in _owners.entries.toList())
          if (peer == null || entry.value == peer)
            () async {
              var keep = false;
              try {
                keep = await allowed(
                  entry.value,
                ).timeout(const Duration(seconds: 2));
              } catch (_) {}
              return keep ? null : entry.key;
            }(),
      ]);
      for (final target in targets.whereType<String>()) {
        await _revoke(target);
      }
    });
    _tail = work.then<void>((_) {}, onError: (Object _) {});
    return work;
  }

  Future<int?> _exchange(Uint8List record, {bool? dial}) async {
    try {
      _child.stdin.add(record);
      await _child.stdin.flush();
      if (!await _lines.moveNext().timeout(const Duration(seconds: 10))) {
        throw StateError('Worker stopped');
      }
      final line = _lines.current;
      if (line == 'REJECT 0') return null;
      final fields = line.split(' ');
      final passive = line == 'LISTEN 0' && dial == null;
      if (fields.length != 2 ||
          fields.first != (dial == false || passive ? 'LISTEN' : 'DIAL')) {
        throw StateError('Unexpected response');
      }
      final port = int.parse(fields[1]);
      if ((!passive && port < 1024) || port > 65535 || !await _enabled()) {
        throw StateError('Mesh unavailable');
      }
      return port;
    } catch (_) {
      // A broken control pipe no longer has reliable request boundaries.
      await close();
      rethrow;
    }
  }

  bool _availableFor(EmbeddedYggdrasil other) =>
      running &&
      !_pending.contains(other.publicKey) &&
      !_routes.containsKey(other.listener.transport) &&
      !_routes.values.any((r) => r.device == other._device) &&
      _pending.length + _routes.length < 32;

  /// In a local stand both peers are owned by the caller. Never consume a
  /// loopback endpoint from a message or relay.
  @visibleForTesting
  Future<void> pairLocal(EmbeddedYggdrasil recipient) async {
    final existing = recipient._listeners[publicKey];
    if (publicKey == recipient.publicKey ||
        _device == recipient._device ||
        !_availableFor(recipient) ||
        !recipient.running ||
        recipient._pending.contains(publicKey) ||
        (existing == null
            ? !recipient._availableFor(this)
            : existing.device != _device)) {
      throw StateError('Invalid mesh pair');
    }
    _pending.add(recipient.publicKey);
    recipient._pending.add(publicKey);
    try {
      final link = existing?.port ?? await recipient._attach(this, null);
      if (link == 0) throw StateError('Mesh listener rejected');
      recipient._listeners[publicKey] = (device: _device, port: link);
      final port = await _attach(recipient, link);
      if (port == 0 || !await recipient._enabled() || !await _enabled()) {
        throw StateError('Mesh link unavailable');
      }
      _routes[recipient.listener.transport] = (
        device: recipient._device,
        dialPort: port,
      );
      recipient._routes[listener.transport] = (device: _device, dialPort: null);
    } finally {
      _pending.remove(recipient.publicKey);
      recipient._pending.remove(publicKey);
    }
  }

  // Snapshot only signed, locally provisioned outgoing routes. Translation
  // still rechecks the active device and adapter when the join is issued.
  List<({NodeId device, NodeId owner, String target})> get outboundRoutes => [
    for (final entry in _owners.entries)
      if (_routes[entry.key] case final route?)
        if (route.dialPort != null)
          (device: route.device, owner: entry.value, target: entry.key),
  ];

  /// The helper assigned this side to accept the authorized inbound session.
  bool listensFor(BootstrapInvite invite) {
    final route = _routes[invite.transport];
    return running &&
        listener.canAdvertise &&
        route != null &&
        route.device == invite.nodeId &&
        route.dialPort == null;
  }

  /// Translate only the authorized transport, retaining the remote Veil proof.
  Future<String> forDial(String uri) async {
    final invite = BootstrapInvite.parse(uri);
    final target = invite.transport;
    if (target == null || !isYggdrasilTransport(target)) return uri;
    final route = _routes[target];
    final port = route?.dialPort;
    if (!listener.canAdvertise ||
        port == null ||
        invite.nodeId != route?.device ||
        !await _enabled() ||
        !listener.canAdvertise ||
        _routes[target] != route) {
      throw StateError('No approved mesh session');
    }
    return BootstrapInvite(
      publicKey: invite.publicKey,
      nonce: invite.nonce,
      algo: invite.algo,
      transport: 'tcp://[::1]:$port',
    ).toUri();
  }

  Future<void> close() => _closing ??= _stop();

  Future<void> _stop() async {
    _networkRevision++;
    _discovery?.close();
    _sleepTimer?.cancel();
    if (_sleep?.isCompleted == false) _sleep?.complete();
    unawaited(_network?.cancel());
    unawaited(_child.stdin.close().catchError((Object _) {}));
    try {
      await _child.exitCode.timeout(const Duration(seconds: 3));
    } on TimeoutException {
      _child.kill(ProcessSignal.sigkill);
      await _child.exitCode;
    } finally {
      await _lines.cancel();
    }
  }
}
