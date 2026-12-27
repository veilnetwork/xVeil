import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../storage/storage.dart';
import 'mesh_dht.dart';
import 'mesh_snapshot.dart';

const meshPreferencesKey = 'node.yggdrasil.neighbours.v1';
const _cacheKey = 'node.yggdrasil.lastGood.v1';

enum MeshChoice { automatic, custom, mixed }

class MeshPeer {
  MeshPeer._(this.ip, this.port, this.key);
  final InternetAddress ip;
  final int port;
  final String key;
  String get spec => '${ip.address}:$port#$key';
  static final _pattern = RegExp(
    r'^([0-9.]+):([1-9][0-9]{0,4})#([0-9a-f]{64})$',
  );

  static MeshPeer? parse(String value) {
    final m = _pattern.firstMatch(value);
    if (m == null) return null;
    final ip = InternetAddress.tryParse(m[1]!);
    final port = int.parse(m[2]!);
    if (ip == null ||
        !publicMeshIp(ip) ||
        ip.rawAddress.join('.') != m[1] ||
        port > 65535 ||
        m[3] == '0' * 64) {
      return null;
    }
    return MeshPeer._(ip, port, m[3]!);
  }

  Uint8List record() {
    final data = Uint8List(39);
    for (var i = 0; i < 32; i++) {
      data[i] = int.parse(key.substring(2 * i, 2 * i + 2), radix: 16);
    }
    data[32] = 8;
    data[33] = port >> 8;
    data[34] = port & 255;
    data.setRange(35, 39, ip.rawAddress);
    return data;
  }
}

class MeshPreferences {
  MeshPreferences(this.choice, this.peers);
  final MeshChoice choice;
  final List<MeshPeer> peers;
  String get text => peers.map((p) => p.spec).join('\n');
  String get encoded => '${choice.name}\n$text';
  static MeshPreferences parse(MeshChoice choice, String text) {
    final peers = <String, MeshPeer>{};
    for (final value in const LineSplitter().convert(text)) {
      if (value.trim().isEmpty) continue;
      final p = MeshPeer.parse(value.trim());
      if (p == null || peers.length >= 8) {
        throw const FormatException('Invalid neighbour');
      }
      peers[p.spec] = p;
    }
    if (choice != MeshChoice.automatic && peers.isEmpty) {
      throw const FormatException('Missing neighbour');
    }
    return MeshPreferences(choice, peers.values.toList());
  }

  static Future<MeshPreferences> read(Storage storage) async {
    final value = await storage.getSetting(meshPreferencesKey);
    if (value == null) return MeshPreferences(MeshChoice.automatic, []);
    final split = value.indexOf('\n');
    if (split < 0) throw const FormatException('Invalid neighbour policy');
    final choice = MeshChoice.values.asNameMap()[value.substring(0, split)];
    if (choice == null) throw const FormatException('Unknown neighbour policy');
    return parse(choice, value.substring(split + 1));
  }
}

typedef MeshSource = Future<List<MeshPeer>> Function();

/// One pass over candidates. Never let a successful directory fetch mask
/// an outage of all its actual peers. Resume the next source on failure.
Stream<MeshPeer> meshCandidates(
  MeshPreferences preferences, {
  required MeshPeer? cached,
  required MeshSource github,
  required MeshSource? dht,
  required List<MeshPeer> reserve,
  required bool Function() active,
}) async* {
  final seen = <String>{};
  for (final source in <MeshSource>[
    if (preferences.choice != MeshChoice.automatic)
      () async => preferences.peers,
    if (preferences.choice != MeshChoice.custom) ...[
      () async => [?cached],
      github,
      ?dht,
      () async => reserve,
    ],
  ]) {
    if (!active()) return;
    List<MeshPeer> list;
    try {
      list = await source();
    } catch (_) {
      continue;
    }
    for (final peer in list) {
      if (!active()) return;
      if (seen.add(peer.spec)) yield peer;
    }
  }
}

class MeshDiscovery {
  MeshDiscovery(this.storage, this.preferences, this.allowDht);
  final Storage storage;
  final MeshPreferences preferences;
  final bool allowDht;
  final _client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
  final directory = MeshDht();
  bool closed = false;
  void close() {
    closed = true;
    _client.close(force: true);
    directory.close();
  }

  Future<void> remember(MeshPeer p) async {
    if (closed ||
        preferences.choice == MeshChoice.custom ||
        preferences.peers.any((v) => v.spec == p.spec)) {
      return;
    }
    await storage.putSetting(
      _cacheKey,
      '${DateTime.now().millisecondsSinceEpoch} ${p.spec}',
    );
  }

  Future<MeshPeer?> _cached() async {
    final fields = (await storage.getSetting(_cacheKey))?.split(' ');
    if (fields == null || fields.length != 2) return null;
    final age =
        DateTime.now().millisecondsSinceEpoch - (int.tryParse(fields[0]) ?? 0);
    if (age < 0 || age > const Duration(days: 7).inMilliseconds) return null;
    return MeshPeer.parse(fields[1]);
  }

  Future<List<MeshPeer>> _page(String path) async {
    final url = Uri.https(
      'raw.githubusercontent.com',
      '/yggdrasil-network/public-peers/master/$path.md',
    );
    final request = await _client.getUrl(url);
    request.followRedirects = false;
    final response = await request.close();
    final bytes = BytesBuilder(copy: false);
    await for (final block in response) {
      if (closed ||
          response.statusCode != 200 ||
          bytes.length + block.length > 65536) {
        throw const FormatException();
      }
      bytes.add(block);
    }
    return parsePage(utf8.decode(bytes.takeBytes()), (host) async {
      if (closed) return [];
      return InternetAddress.lookup(host, type: InternetAddressType.IPv4);
    });
  }

  static Future<List<MeshPeer>> parsePage(
    String text,
    Future<List<InternetAddress>> Function(String) resolve,
  ) async {
    final matches = RegExp(
      r'`tcp://([a-z0-9.-]{1,253}):([1-9][0-9]{0,4})\?key=([a-f0-9]{64})`',
    ).allMatches(text);
    final results = await Future.wait(
      matches.take(10).map((m) async {
        final host = m[1]!;
        if (int.parse(m[2]!) > 65535) return null;
        final literal = InternetAddress.tryParse(host);
        if (literal == null &&
            (!RegExp(
                  r'^[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z]{2,}$',
                ).hasMatch(host) ||
                host.endsWith('.local') ||
                host.endsWith('.internal') ||
                host.endsWith('.localhost'))) {
          return null;
        }
        try {
          for (final ip in literal != null ? [literal] : await resolve(host)) {
            final p = MeshPeer.parse('${ip.address}:${m[2]}#${m[3]}');
            if (p != null) return p;
          }
        } catch (_) {}
        return null;
      }),
    );
    return results.whereType<MeshPeer>().toList();
  }

  Future<List<MeshPeer>> github() async {
    // Only the upstream pages with pinned TCP neighbours. Never follow
    // links in markdown or send profile identifiers to a directory.
    final pages = await Future.wait(
      [
        'europe/cyprus',
        'europe/germany',
        'europe/poland',
        'europe/sweden',
        'north-america/united-states',
      ].map((path) async {
        try {
          return await _page(path).timeout(const Duration(seconds: 6));
        } catch (_) {
          return <MeshPeer>[];
        }
      }),
    );
    return pages.expand((v) => v).toList()..shuffle(Random.secure());
  }

  Future<List<MeshPeer>> _dht() async {
    const seqKey = 'node.yggdrasil.directorySeq.v1';
    final floor = int.parse(await storage.getSetting(seqKey) ?? '0');
    if (closed) return [];
    final item = (await directory.query(floor)).record;
    if (item == null || closed) return [];
    final peers = decodeMeshList(item);
    if (peers.isNotEmpty && !closed) {
      await storage.putSetting(seqKey, item.seq.toString());
    }
    return peers;
  }

  Stream<MeshPeer> candidates() async* {
    final automatic = preferences.choice != MeshChoice.custom;
    final cached = automatic ? await _cached() : null;
    if (closed) return;
    // Refresh while the last known neighbour connects.
    final refresh = cached != null && preferences.choice == MeshChoice.automatic
        ? github()
        : null;
    yield* meshCandidates(
      preferences,
      cached: cached,
      github: () => refresh ?? github(),
      dht: allowDht ? () => _dht() : null,
      reserve: reservePeers.map((v) => MeshPeer.parse(v)!).toList()
        ..shuffle(Random.secure()),
      active: () => !closed,
    );
  }
}

List<MeshPeer> decodeMeshList(MeshRecord record) {
  final fields = ascii.decode(record.value).split('\n');
  final expires = int.tryParse(fields.first);
  if (expires == null ||
      DateTime.now().millisecondsSinceEpoch ~/ 1000 >= expires) {
    return [];
  }
  return fields.skip(1).map(MeshPeer.parse).whereType<MeshPeer>().toList()
    ..shuffle(Random.secure());
}
