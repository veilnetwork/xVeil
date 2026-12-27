import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../node/mesh_dht.dart';

class DesktopHost {
  DesktopHost._(this._port, this._credential);
  final int _port;
  HttpClient? _checking;
  final String _credential;
  static const build = String.fromEnvironment(
    'XVEIL_VERSION',
    defaultValue: 'dev',
  );
  static final version = build.split('+').first;
  static bool get desktop =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;
  static final instance = _load();
  static DesktopHost? _load() {
    if (!desktop) return null;
    final m = RegExp(
      r'^([0-9]{1,5}):([a-f0-9]{64})$',
    ).firstMatch(Platform.environment['XVEIL_DESKTOP_HOST'] ?? '');
    if (m == null) return null;
    final port = int.parse(m[1]!);
    return port >= 1024 && port <= 65535 ? DesktopHost._(port, m[2]!) : null;
  }

  Future<Map<String, dynamic>> _post(
    String route,
    Map<String, Object> data,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 3)
      ..findProxy = (_) => 'DIRECT';
    if (route == 'check') _checking = client;
    try {
      return await (() async {
        final request = await client.postUrl(
          Uri.http('127.0.0.1:$_port', '/$route'),
        );
        request.followRedirects = false;
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer $_credential',
        );
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(data));
        final response = await request.close();
        if (response.statusCode != 200 || response.contentLength > 2048) {
          throw const FormatException();
        }
        final bytes = <int>[];
        await for (final block in response) {
          if (bytes.length + block.length > 2048) throw const FormatException();
          bytes.addAll(block);
        }
        return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      })().timeout(
        route == 'check'
            ? const Duration(minutes: 11)
            : const Duration(seconds: 8),
      );
    } finally {
      if (identical(_checking, client)) _checking = null;
      client.close(force: true);
    }
  }

  Future<void> ready() async {
    final reply = await _post('ready', {'version': version});
    if (reply['status'] != 'ready') throw const FormatException();
  }

  Future<void> cancel() async {
    _checking?.close(force: true);
    await _post('cancel', {});
  }

  Future<bool> restart(String pending) async =>
      (await _post('restart', {'version': pending}))['status'] == 'restart';

  Future<({String status, String? version})> check(
    List<DhtEndpoint> peers,
  ) async {
    final reply = await _post('check', {
      'version': version,
      'peers': [
        for (final peer in peers.take(8)) 'http://${peer.$1}:${peer.$2}',
      ],
    });
    return (
      status: reply['status'] as String,
      version: reply['version'] as String?,
    );
  }
}
