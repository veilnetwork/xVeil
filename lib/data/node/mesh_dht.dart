// BEP 44 mutable item lookup. No provider, peer announcements, incoming
// service, profile identifiers or torrent searches. Publication is a separate
// operator command. Each lookup has a fresh random read-only KRPC identity.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hashes;
import 'package:cryptography/cryptography.dart';

import 'mesh_snapshot.dart';

typedef _Endpoint = (String, int);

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

class MeshRecord {
  const MeshRecord(this.seq, this.value, this.signature);
  final int seq;
  final Uint8List value, signature;
  static final key = base64Decode(meshPublisher);
  static final target = hashes.sha1.convert(key).bytes;
  static MeshRecord get snapshot => MeshRecord(
    snapshotSeq,
    base64Decode(snapshotData),
    base64Decode(snapshotSignature),
  );
  Future<bool> valid(int floor) async {
    if (seq < floor ||
        seq < snapshotSeq ||
        value.isEmpty ||
        value.length > 1000 ||
        signature.length != 64) {
      return false;
    }
    final bytes = _encode({'seq': seq, 'v': value});
    return Ed25519().verify(
      bytes.sublist(1, bytes.length - 1),
      signature: Signature(
        signature,
        publicKey: SimplePublicKey(key, type: KeyPairType.ed25519),
      ),
    );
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

  // Record validation is separate from network parsing to bound verification
  // work on unsolicited replies. Transactions include both address and port.
  Future<({MeshRecord? record, int puts})> query(
    int floor, {
    MeshRecord? publish,
  }) async {
    if (publish != null && !await publish.valid(floor)) {
      throw const FormatException();
    }
    final seeds = await Future.wait(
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
    if (_closed) return (record: null, puts: 0);
    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    if (_closed) {
      socket.close();
      return (record: null, puts: 0);
    }
    _socket = socket;
    final id = _random(20);
    final queue = <_Endpoint, List<int>>{};
    for (final addr in seeds.expand((a) => a).where(publicMeshIp)) {
      queue[(addr.address, 6881)] = List.filled(20, 255);
    }
    final sent = <_Endpoint>{};
    final pending = <String, (_Endpoint, bool)>{};
    final tokens = <_Endpoint, (Uint8List, List<int>)>{};
    final candidates = <MeshRecord>[];
    var puts = 0, received = 0;
    final target = MeshRecord.target;
    List<int> distance(List<int> other) =>
        List.generate(20, (i) => target[i] ^ other[i]);
    int compare(List<int> a, List<int> b) {
      for (var i = 0; i < 20; i++) {
        if (a[i] != b[i]) return a[i] - b[i];
      }
      return 0;
    }

    void send(_Endpoint peer, [Uint8List? token]) {
      final tx = _random(6);
      final isPut = token != null;
      final a = <String, Object>{'id': id};
      if (isPut) {
        a.addAll({
          'token': token,
          'k': MeshRecord.key,
          'seq': publish!.seq,
          'sig': publish.signature,
          'v': publish.value,
        });
      } else {
        a['target'] = target;
      }
      pending[base64Encode(tx)] = (peer, isPut);
      try {
        socket.send(
          _encode({
            'a': a,
            'q': isPut ? 'put' : 'get',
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
        if (r['k'] is Uint8List &&
            base64Encode(r['k'] as Uint8List) == meshPublisher &&
            candidates.length < 16) {
          candidates.add(
            MeshRecord(
              r['seq'] as int,
              r['v'] as Uint8List,
              r['sig'] as Uint8List,
            ),
          );
        }
      } catch (_) {
        /* Ignore malformed or unrelated datagrams. */
      }
    }, onError: (Object _) {});
    try {
      MeshRecord? best;
      for (int round = 0; round < 16 && !_closed; round++) {
        final next = queue.keys.toList()
          ..sort((a, b) => compare(queue[a]!, queue[b]!));
        for (final addr in next.take(4)) {
          queue.remove(addr);
          if (sent.add(addr)) send(addr);
        }
        await Future<void>.delayed(const Duration(milliseconds: 330));
        while (candidates.isNotEmpty && !_closed) {
          final item = candidates.removeLast();
          if ((best == null || item.seq > best.seq) &&
              await item.valid(floor)) {
            best = item;
          }
        }
        if (best != null && publish == null && round >= 5) break;
        if (queue.isEmpty && pending.isEmpty) break;
      }
      if (!_closed &&
          publish != null &&
          (best == null || best.seq <= publish.seq)) {
        final nearest = tokens.entries.toList()
          ..sort((a, b) => compare(a.value.$2, b.value.$2));
        for (final entry in nearest.take(12)) {
          send(entry.key, entry.value.$1);
        }
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      return (record: best, puts: puts);
    } finally {
      await sub.cancel();
      socket.close();
      _socket = null;
    }
  }
}
