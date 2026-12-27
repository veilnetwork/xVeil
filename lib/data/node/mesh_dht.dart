// BEP 5 rendezvous. No profile identity, server, publisher or catalog.
// Only the explicit operator tool supplies a port to announce.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hashes;

const meshTopic = 'xveil-yggdrasil-bootstrap-v1';

typedef DhtEndpoint = (String, int);

Uint8List _encode(Object v) {
  final out = BytesBuilder();
  void add(Object value) {
    if (value is int) {
      out.add(ascii.encode('i${value}e'));
    } else if (value is Map<String, Object>) {
      out.addByte(100);
      for (final key in value.keys.toList()..sort()) {
        add(key);
        add(value[key]!);
      }
      out.addByte(101);
    } else {
      final bytes = value is String ? ascii.encode(value) : value as List<int>;
      out.add(ascii.encode('${bytes.length}:'));
      out.add(bytes);
    }
  }

  add(v);
  return out.takeBytes();
}

class _Decoder {
  _Decoder(this.data);
  final Uint8List data;
  int pos = 0, count = 0;
  int number(int stop) {
    final start = pos;
    while (pos < data.length && data[pos] != stop) {
      pos++;
    }
    if (pos == data.length || pos - start > 18) throw const FormatException();
    final text = ascii.decode(data.sublist(start, pos++));
    final n = int.parse(text, radix: 10);
    if (n.toString() != text) throw const FormatException();
    return n;
  }

  Object read([int depth = 0]) {
    if (++count > 128 || depth > 5 || pos >= data.length) {
      throw const FormatException();
    }
    final token = data[pos];
    if (token == 105) {
      pos++;
      return number(101);
    }
    if (token == 100 || token == 108) {
      pos++;
      final map = <String, Object>{};
      final list = <Object>[];
      while (pos < data.length && data[pos] != 101) {
        if (token == 108) {
          list.add(read(depth + 1));
          continue;
        }
        final key = ascii.decode(read(depth + 1) as Uint8List);
        if (map.containsKey(key)) throw const FormatException();
        map[key] = read(depth + 1);
      }
      if (pos++ >= data.length) throw const FormatException();
      return token == 108 ? list : map;
    }
    final size = number(58);
    if (size < 0 || size > data.length - pos) throw const FormatException();
    final start = pos;
    pos += size;
    return Uint8List.sublistView(data, start, pos);
  }
}

bool publicMeshIp(InternetAddress address) {
  final b = address.rawAddress;
  if (b.length != 4) return false;
  final a = b[0], n = b[1];
  return !(a == 0 ||
      a == 10 ||
      a == 127 ||
      a >= 224 ||
      a == 100 && n >= 64 && n <= 127 ||
      a == 169 && n == 254 ||
      a == 172 && n >= 16 && n <= 31 ||
      a == 192 &&
          (n == 168 ||
              n == 0 && (b[2] == 0 || b[2] == 2) ||
              n == 88 && b[2] == 99) ||
      a == 198 && (n == 18 || n == 19 || n == 51 && b[2] == 100) ||
      a == 203 && n == 0 && b[2] == 113);
}

/// Referrals carry no trust. Keep at most one candidate per IPv4 /24.
/// Only public unicast high ports are eligible for automatic dialing.
class DhtCandidates {
  final _items = <String, DhtEndpoint>{};
  List<DhtEndpoint> get items =>
      _items.values.toList()..shuffle(Random.secure());

  void add(Object? values) {
    if (values is! List || values is Uint8List) return;
    for (final compact in values) {
      if (_items.length >= 32) return;
      if (compact is! Uint8List || compact.length != 6) continue;
      final ip = InternetAddress.fromRawAddress(compact.sublist(0, 4));
      final port = compact[4] * 256 + compact[5];
      if (!publicMeshIp(ip) || port < 1024) continue;
      _items.putIfAbsent(compact.take(3).join('.'), () => (ip.address, port));
    }
  }
}

class MeshDht {
  final _rng = Random.secure();
  Uint8List _random(int n) =>
      Uint8List.fromList(List.generate(n, (_) => _rng.nextInt(256)));
  bool _closed = false;
  RawDatagramSocket? _socket;
  void close() {
    _closed = true;
    _socket?.close();
  }

  Future<
    ({List<DhtEndpoint> peers, int announcements, List<DhtEndpoint> contacts})
  >
  query(
    String topic, {
    int? announcePort,
    List<DhtEndpoint> bootstrap = const [],
  }) async {
    if (topic.isEmpty ||
        topic.length > 192 ||
        (announcePort != null &&
            (announcePort < 1024 || announcePort > 65535))) {
      throw const FormatException('Invalid rendezvous');
    }
    const empty = (
      peers: <DhtEndpoint>[],
      announcements: 0,
      contacts: <DhtEndpoint>[],
    );
    final seeds = bootstrap.isNotEmpty
        ? <List<InternetAddress>>[]
        : await Future.wait(
            [
              'router.bittorrent.com',
              'dht.transmissionbt.com',
              'router.utorrent.com',
            ].map((host) async {
              try {
                return await InternetAddress.lookup(
                  host,
                  type: InternetAddressType.IPv4,
                ).timeout(const Duration(seconds: 3));
              } catch (_) {
                return <InternetAddress>[];
              }
            }),
          );
    if (_closed) return empty;
    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    if (_closed) {
      socket.close();
      return empty;
    }
    _socket = socket;
    final id = _random(20);
    final queue = <DhtEndpoint, List<int>>{};
    for (final addr in seeds.expand((a) => a).where(publicMeshIp)) {
      queue[(addr.address, 6881)] = List.filled(20, 255);
    }
    for (final entry in bootstrap.take(16)) {
      final ip = InternetAddress.tryParse(entry.$1);
      if (ip != null &&
          publicMeshIp(ip) &&
          entry.$2 >= 1 &&
          entry.$2 <= 65535) {
        queue[(ip.address, entry.$2)] = List.filled(20, 255);
      }
    }
    final contacts = <String, DhtEndpoint>{};
    final sent = <DhtEndpoint>{};
    final pending = <String, (DhtEndpoint, bool)>{};
    final tokens = <DhtEndpoint, (Uint8List, List<int>)>{};
    final candidates = DhtCandidates();
    var puts = 0, received = 0;
    final target = hashes.sha1.convert(utf8.encode(topic)).bytes;
    List<int> distance(List<int> other) =>
        List.generate(20, (i) => target[i] ^ other[i]);
    int compare(List<int> a, List<int> b) {
      for (var i = 0; i < 20; i++) {
        if (a[i] != b[i]) return a[i] - b[i];
      }
      return 0;
    }

    void send(DhtEndpoint peer, [Uint8List? token]) {
      final tx = _random(6);
      final isPut = token != null;
      final a = <String, Object>{'id': id, 'info_hash': target};
      if (isPut) {
        a.addAll({'token': token, 'port': announcePort!, 'implied_port': 0});
      }
      pending[base64Encode(tx)] = (peer, isPut);
      try {
        socket.send(
          _encode({
            'a': a,
            'q': isPut ? 'announce_peer' : 'get_peers',
            'ro': 1,
            't': tx,
            'y': 'q',
          }),
          InternetAddress(peer.$1),
          peer.$2,
        );
      } on SocketException {
        pending.remove(base64Encode(tx));
      }
    }

    final sub = socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      try {
        final d = socket.receive();
        if (d == null || ++received > 200 || d.data.length > 2048) return;
        final decoder = _Decoder(d.data);
        final message = decoder.read() as Map<String, Object>;
        if (decoder.pos != d.data.length ||
            ascii.decode(message['y'] as Uint8List) != 'r') {
          return;
        }
        final tx = base64Encode(message['t'] as Uint8List);
        final attempt = pending[tx];
        if (attempt == null || attempt.$1 != (d.address.address, d.port)) {
          return;
        }
        pending.remove(tx);
        final r = message['r'] as Map<String, Object>;
        final node = r['id'] as Uint8List;
        if (node.length != 20) return;
        if (attempt.$2) {
          puts++;
          return;
        }
        contacts[attempt.$1.$1.split('.').take(3).join('.')] = attempt.$1;
        candidates.add(r['values']);
        final token = r['token'];
        if (token is Uint8List && token.isNotEmpty && token.length <= 64) {
          tokens[attempt.$1] = (token, distance(node));
        }
        final nodes = r['nodes'];
        if (nodes is Uint8List && nodes.length % 26 == 0) {
          for (int i = 0; i < nodes.length && queue.length < 256; i += 26) {
            final host = InternetAddress.fromRawAddress(
              nodes.sublist(i + 20, i + 24),
            );
            final port = nodes[i + 24] * 256 + nodes[i + 25];
            final endpoint = (host.address, port);
            if (publicMeshIp(host) && port > 1023 && !sent.contains(endpoint)) {
              queue[endpoint] = distance(nodes.sublist(i, i + 20));
            }
          }
        }
      } catch (_) {
        /* Ignore malformed or unrelated datagrams. */
      }
    }, onError: (Object _) {});
    try {
      for (int round = 0; round < 16 && !_closed; round++) {
        final next = queue.keys.toList()
          ..sort((a, b) => compare(queue[a]!, queue[b]!));
        for (final addr in next.take(4)) {
          queue.remove(addr);
          if (sent.add(addr)) send(addr);
        }
        await Future<void>.delayed(const Duration(milliseconds: 330));
        if (queue.isEmpty && pending.isEmpty) break;
      }
      if (!_closed && announcePort != null) {
        final nearest = tokens.entries.toList()
          ..sort((a, b) => compare(a.value.$2, b.value.$2));
        for (final entry in nearest.take(12)) {
          send(entry.key, entry.value.$1);
        }
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      return (
        peers: candidates.items,
        announcements: puts,
        contacts: contacts.values.take(12).toList(),
      );
    } finally {
      await sub.cancel();
      socket.close();
      _socket = null;
    }
  }
}
