import 'dart:io';

import '../transport/bootstrap_invite.dart';

const yggdrasilSetting = 'p2p.yggdrasil.v1';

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
  const YggdrasilListener._(this.transport);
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

  String get config =>
      '\n[[listen]]\nid = "0x00000002"\n'
      'transport = "$transport"\nvisibility = "trusted"\n';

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
      for (final host in hosts.take(2)) {
        try {
          if (await available(host, port).timeout(deadline)) {
            return YggdrasilListener._('tcp://[$host]:$port');
          }
        } catch (_) {
          // A VPN interface can disappear between enumeration and bind.
        }
      }
    } catch (_) {
      // Optional interface or setting unavailable. Keep the primary listener.
    }
    return null;
  }
}
