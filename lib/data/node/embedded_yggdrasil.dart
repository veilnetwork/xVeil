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
import 'yggdrasil.dart';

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
  bool _assigned = false;
  Future<void>? _closing;
  String? _remote;
  late final int _localPort;
  int? _dialPort;

  // Present the mesh address to the UI and discovery cache. Local worker
  // ports are transient and must never be remembered as bootstrap peers.
  String describeTransport(String transport) {
    final remote = _remote;
    if (remote != null &&
        (transport == 'tcp://[::1]:$_dialPort' ||
            transport == 'tcp://[::1]:$_localPort')) {
      return remote;
    }
    return transport;
  }

  bool get running => !_exited && _closing == null;
  @visibleForTesting
  int get pid => _child.pid;

  static String? bundledWorker() {
    if (!Platform.isMacOS) return null;
    final mac = p.dirname(Platform.resolvedExecutable);
    final contents = p.dirname(mac);
    if (p.basename(mac) != 'MacOS' ||
        p.basename(contents) != 'Contents' ||
        !p.dirname(contents).endsWith('.app')) {
      return null;
    }
    final path = p.join(contents, 'Helpers', 'xveil-yggdrasil');
    return FileSystemEntity.typeSync(path, followLinks: false) ==
            FileSystemEntityType.notFound
        ? null
        : path;
  }

  /// Legacy installations have only the system interface. Once an embedded
  /// identity exists, losing its worker must not expose the host's address.
  static Future<String?> systemPermission(
    Storage profile, {
    required bool workerPresent,
  }) async {
    if (await profile.getSetting(yggdrasilSetting) != '1') return null;
    if (await profile.getSetting(yggdrasilSystemOnlySetting) == '1') return '1';
    if (workerPresent || await profile.getSetting(_seedKey) != null) {
      return null;
    }
    return '1';
  }

  static const _seedKey = 'node.yggdrasil.seed.v1';

  static Future<bool> _permitted(Storage profile) async {
    if (await profile.getSetting(yggdrasilSetting) != '1' ||
        await profile.getSetting(yggdrasilSystemOnlySetting) == '1') {
      return false;
    }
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
  }) async {
    if (anonymous ||
        !lanListen ||
        executable == null ||
        !p.isAbsolute(executable)) {
      return null;
    }
    EmbeddedYggdrasil? worker;
    Uint8List? seed;
    try {
      if (await FileSystemEntity.type(executable, followLinks: false) !=
              FileSystemEntityType.file ||
          !await _permitted(profile)) {
        return null;
      }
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
      final child = await Process.start(
        executable,
        const [],
        includeParentEnvironment: false,
      );
      final lines = StreamIterator(
        child.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      );
      worker = EmbeddedYggdrasil._(child, lines, profile);
      unawaited(child.stderr.drain<void>().catchError((Object _) {}));
      unawaited(child.stdin.done.catchError((Object _) {}));
      final owner = worker;
      unawaited(
        child.exitCode.then((_) {
          owner._exited = true;
        }),
      );
      child.stdin.add(seed);
      await child.stdin.flush();
      final fields = await worker._reply('XVEIL1', 3);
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
        () => owner.running && owner._remote != null,
      );
      return worker;
    } catch (_) {
      await worker?.close();
      return null;
    } finally {
      wipeSecretBytes(seed);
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

  Future<int> _attach(EmbeddedYggdrasil other, int? linkPort) async {
    if (_assigned || identical(this, other) || publicKey == other.publicKey) {
      throw StateError('Invalid mesh pair');
    }
    _assigned = true;
    try {
      if (!await _enabled() || !await other._enabled()) {
        throw StateError('Mesh disabled');
      }
      final record = Uint8List(37)
        ..setRange(0, 32, NodeId.fromHex(other.publicKey).bytes);
      final dial = linkPort != null;
      ByteData.sublistView(record)
        ..setUint8(32, dial ? 1 : 0)
        ..setUint16(33, linkPort ?? 0)
        ..setUint16(35, _localPort);
      _child.stdin.add(record);
      await _child.stdin.flush();
      final port = int.parse((await _reply(dial ? 'DIAL' : 'LISTEN', 2))[1]);
      if (port < 1024 || port > 65535 || !await _enabled()) {
        throw StateError('Mesh unavailable');
      }
      _remote = other.listener.transport;
      if (dial) _dialPort = port;
      return port;
    } catch (_) {
      await close();
      rethrow;
    }
  }

  /// In a local stand both peers are owned by the caller. Never consume a
  /// loopback endpoint from a message or relay.
  @visibleForTesting
  Future<void> pairLocal(EmbeddedYggdrasil recipient) async {
    final link = await recipient._attach(this, null);
    try {
      await _attach(recipient, link);
    } catch (_) {
      await recipient.close();
      rethrow;
    }
  }

  /// Translate only the authorized transport, retaining the remote Veil proof.
  Future<String> forDial(String uri) async {
    final invite = BootstrapInvite.parse(uri);
    final target = invite.transport;
    if (target == null || !isYggdrasilTransport(target)) return uri;
    final port = _dialPort;
    if (target != _remote || port == null || !await _enabled()) {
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
