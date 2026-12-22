import 'dart:io';

import '../storage/storage.dart';
import '../transport/bootstrap_invite.dart';

const yggdrasilSetting = 'p2p.yggdrasil.v1';
const yggdrasilPortSetting = 'p2p.yggdrasil.port.v1';

/// System Yggdrasil node addresses only. The adjacent 0300::/8 is routed
/// subnet space and must not be selected as the device identity.
String? yggdrasilHost(String host) {
  if (host.contains('%') || !host.contains(':')) return null;
  final ip = InternetAddress.tryParse(host);
  if (ip == null || ip.rawAddress.length != 16 || ip.rawAddress.first != 2) {
    return null;
  }
  return InternetAddress.fromRawAddress(ip.rawAddress).address;
}

bool isYggdrasilTransport(String transport) {
  final uri = Uri.tryParse(transport);
  return uri != null && uri.hasAuthority && yggdrasilHost(uri.host) != null;
}

bool isCanonicalYggdrasilEndpoint(String transport) {
  final uri = Uri.tryParse(transport);
  if (uri == null || !uri.hasPort || uri.port < 1 || uri.port > 65535) {
    return false;
  }
  final host = yggdrasilHost(uri.host);
  return host != null && transport == 'tcp://[$host]:${uri.port}';
}

class YggdrasilListener {
  YggdrasilListener._(this.transport, [this._local, this._connected])
    : _systemAddresses = null;

  YggdrasilListener._system(this.transport, this._systemAddresses)
    : _local = null,
      _connected = null;

  factory YggdrasilListener.embedded(
    String host,
    int port,
    bool Function() connected,
  ) {
    if (yggdrasilHost(host) != host || port < 1024 || port >= 65535) {
      throw ArgumentError('Invalid Yggdrasil node endpoint');
    }
    // This port belongs to the private IPv6 stack. The host bind may
    // change on every unlock without invalidating signed announcements.
    return YggdrasilListener._(
      'tcp://[$host]:9000',
      'tcp://[::1]:$port',
      connected,
    );
  }

  final String? _local;
  final bool Function()? _connected;
  final Future<List<String>> Function()? _systemAddresses;
  Future<bool>? _checking;

  /// The system interface can disappear independently of the default
  /// network. A different address cannot replace a live native bind.
  Future<bool> hasLocalAddress() {
    final read = _systemAddresses;
    if (read == null || _revoked) return Future.value(canAdvertise);
    return _checking ??= _checkAddress(
      read,
    ).whenComplete(() => _checking = null);
  }

  Future<bool> _checkAddress(Future<List<String>> Function() read) async {
    try {
      final addresses = await read().timeout(const Duration(milliseconds: 500));
      final host = Uri.parse(transport).host;
      return !_revoked && addresses.map(yggdrasilHost).contains(host);
    } catch (_) {
      return false;
    }
  }

  // The host listener is configured at native node boot. Stop sharing and
  // initiating connections immediately, even while the old bind still exists.
  // Only reopening the profile can establish a new listener after revocation.
  bool _revoked = false;
  void revoke() => _revoked = true;
  bool get canAdvertise => !_revoked && (_connected?.call() ?? true);
  final String transport;

  /// The proof belongs to the live node key. A distinct device key
  /// cannot stand in for the contact's public identity.
  BootstrapInvite? invitationFor(
    BootstrapInvite identity,
    BootstrapInvite node,
  ) {
    if (node.nonce.isEmpty || node.nodeId != identity.nodeId) return null;
    return BootstrapInvite(
      publicKey: node.publicKey,
      nonce: node.nonce,
      algo: node.algo,
      transport: transport,
    );
  }

  int get port => Uri.parse(transport).port;

  /// Save only the port after successful node boot. The interface must
  /// always come from the current host, even when a profile is moved.
  Future<void> rememberPort(Storage profile) async {
    if (_local != null) return;
    try {
      await profile
          .putSetting(yggdrasilPortSetting, port.toString())
          .timeout(const Duration(milliseconds: 500));
    } catch (_) {
      // A preference failure must not tear down the running node.
    }
  }

  String get config =>
      '\n[[listen]]\nid = "0x00000002"\n'
      'transport = "${_local ?? transport}"\nvisibility = "trusted"\n';

  static Future<List<String>> _addresses() async => [
    for (final interface in await NetworkInterface.list(
      type: InternetAddressType.IPv6,
    ))
      for (final ip in interface.addresses) ip.address,
  ];

  static Future<bool> _available(String host, int port) async {
    final socket = await ServerSocket.bind(
      InternetAddress(host),
      port,
      v6Only: true,
    );
    await socket.close();
    return true;
  }

  static Future<YggdrasilListener?> discover({
    required bool anonymous,
    required bool lanListen,
    required Future<String?> Function() setting,
    required int port,
    Storage? profile,
    Future<List<String>> Function() addresses = _addresses,
    Future<bool> Function(String, int) available = _available,
  }) async {
    if (anonymous || !lanListen || port < 1 || port > 65535) return null;
    const deadline = Duration(milliseconds: 500);
    try {
      if (await setting().timeout(deadline) != '1') return null;
      final hosts = (await addresses().timeout(
        deadline,
      )).map(yggdrasilHost).whereType<String>().toSet().toList()..sort();
      if (hosts.isEmpty) return null;
      // The main listener alternates ports on profile unlock. Keep the
      // trusted IPv6 endpoint usable for previously shared invitations.
      final ports = <int>{};
      if (profile != null) {
        try {
          final saved = int.tryParse(
            await profile.getSetting(yggdrasilPortSetting).timeout(deadline) ??
                '',
            radix: 10,
          );
          if (saved != null && saved >= 1024 && saved <= 65535) {
            ports.add(saved);
          }
        } catch (_) {
          // A missing preference must not prevent a fresh bind.
        }
      }
      ports.add(port);
      for (final candidate in ports) {
        for (final host in hosts.take(2)) {
          try {
            if (await available(host, candidate).timeout(deadline)) {
              return YggdrasilListener._system(
                'tcp://[$host]:$candidate',
                addresses,
              );
            }
          } catch (_) {
            // A previous listener can still be closing during a profile switch.
          }
        }
      }
    } catch (_) {
      // Optional interface or setting unavailable. Keep the primary listener.
    }
    return null;
  }
}
