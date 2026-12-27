import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../storage/storage.dart';
import 'mesh_dht.dart';
import 'mesh_seeds.dart';

const meshPreferencesKey = 'node.yggdrasil.neighbours.v1';
const _cacheKey = 'node.yggdrasil.lastGood.v1';

enum MeshChoice { automatic, custom, mixed }

class MeshPeer {
  MeshPeer._(this.ip, this.port, this.key);
  final InternetAddress ip;
  final int port;
  final String key;
  String get endpoint => '${ip.address}:$port';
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

  static MeshPeer? referral(DhtEndpoint addr) {
    final ip = InternetAddress.tryParse(addr.$1);
    if (ip == null || !publicMeshIp(ip) || addr.$2 < 1024 || addr.$2 > 65535) {
      return null;
    }
    return MeshPeer._(ip, addr.$2, '');
  }

  Uint8List record() {
    final data = Uint8List(39);
    for (var i = 0; key.isNotEmpty && i < 32; i++) {
      data[i] = int.parse(key.substring(2 * i, 2 * i + 2), radix: 16);
    }
    data[32] = key.isEmpty ? 9 : 8;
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
      if (seen.add(peer.endpoint)) yield peer;
    }
  }
}

class MeshDiscovery {
  MeshDiscovery(
    this.storage,
    this.preferences,
    this.allowDht, {
    this.seeds = const [],
  });
  final Storage storage;
  final MeshPreferences preferences;
  final bool allowDht;
  final directory = MeshDht();
  final List<DhtEndpoint> seeds;
  bool closed = false;
  void close() {
    closed = true;
    directory.close();
  }

  static const _pins = 'node.yggdrasil.knownPeers.v1';
  static const _contacts = 'node.yggdrasil.routers.v1';

  Future<List<MeshPeer>> known() async {
    final entries = await storage.getSetting(_pins);
    return (entries ?? '')
        .split('\n')
        .map(MeshPeer.parse)
        .whereType<MeshPeer>()
        .take(12)
        .toList();
  }

  Future<void> remember(MeshPeer p) async {
    if (closed ||
        preferences.choice == MeshChoice.custom ||
        p.key.isEmpty ||
        preferences.peers.any((v) => v.endpoint == p.endpoint)) {
      return;
    }
    final old = await known();
    if (closed) return;
    await storage.putSetting(
      _pins,
      [
        p,
        ...old.where((v) => v.endpoint != p.endpoint),
      ].take(12).map((v) => v.spec).join('\n'),
    );
    if (!closed) {
      await storage.putSetting(
        _cacheKey,
        '${DateTime.now().millisecondsSinceEpoch} ${p.spec}',
      );
    }
  }

  Future<MeshPeer?> _cached() async {
    final fields = (await storage.getSetting(_cacheKey))?.split(' ');
    if (fields == null || fields.length != 2) return null;
    final age =
        DateTime.now().millisecondsSinceEpoch - (int.tryParse(fields[0]) ?? 0);
    if (age < 0 || age > const Duration(days: 7).inMilliseconds) return null;
    return MeshPeer.parse(fields[1]);
  }

  Future<List<MeshPeer>> _dht() async {
    final saved = await storage.getSetting(_contacts);
    final routers = <DhtEndpoint>[];
    for (final value in (saved ?? '').split('\n')) {
      final pair = value.split(':');
      if (pair.length == 2) {
        routers.add((pair.first, int.tryParse(pair.last) ?? 0));
      }
    }
    if (closed) return [];
    var result = await directory.query(
      meshTopic,
      bootstrap: [...seeds, ...routers],
    );
    if (result.contacts.isEmpty &&
        routers.isNotEmpty &&
        seeds.isEmpty &&
        !closed) {
      result = await directory.query(meshTopic);
    }
    if (closed) return [];
    if (result.contacts.isNotEmpty) {
      await storage.putSetting(
        _contacts,
        result.contacts.map((r) => '${r.$1}:${r.$2}').join('\n'),
      );
    }
    final pins = await known();
    return meshReferrals(result.peers, [
      ...preferences.peers,
      ...reservePeers.map((v) => MeshPeer.parse(v)!),
      ...pins,
    ]);
  }

  Stream<MeshPeer> candidates() async* {
    final cached = preferences.choice == MeshChoice.custom
        ? null
        : await _cached();
    if (closed) return;
    yield* meshCandidates(
      preferences,
      cached: cached,
      dht: allowDht ? _dht : null,
      reserve: reservePeers.map((v) => MeshPeer.parse(v)!).toList()
        ..shuffle(Random.secure()),
      active: () => !closed,
    );
  }
}

List<MeshPeer> meshReferrals(
  List<DhtEndpoint> addresses,
  List<MeshPeer> existing,
) {
  final pins = {for (final p in existing.reversed) p.endpoint: p};
  return addresses
      .map(MeshPeer.referral)
      .whereType<MeshPeer>()
      .map((p) => pins[p.endpoint] ?? p)
      .take(6)
      .toList();
}
