import 'dart:io';

// Test-only adapter, forwarding to one compile-time neighbour.
Future<ServerSocket> wifiBridge() async {
  const wifi = String.fromEnvironment('PROBE_WIFI');
  const uplink = String.fromEnvironment('XVEIL_YGG_UPLINK');
  final usb = Uri.parse('tcp://$uplink');
  if (usb.host != '127.0.0.1') throw StateError('unexpected USB host');
  final target = Uri.parse('tcp://$wifi');
  final bridge = await ServerSocket.bind(
    InternetAddress.loopbackIPv4,
    usb.port,
  );
  bridge.listen((local) async {
    Socket? remote;
    try {
      final link = remote = await Socket.connect(
        InternetAddress(target.host),
        target.port,
        timeout: const Duration(seconds: 5),
      );
      await Future.any([local.addStream(link), link.addStream(local)]);
    } catch (_) {
      // A retry can arrive while the isolated neighbour is still paused.
    } finally {
      remote?.destroy();
      local.destroy();
    }
  });
  return bridge;
}
