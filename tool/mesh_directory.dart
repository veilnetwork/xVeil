import 'dart:io';
import 'dart:convert';
import 'package:xveil/data/node/mesh_dht.dart';

Future<void> main(List<String> args) async {
  if (args.length != 1 || !['publish', 'lookup'].contains(args.single)) {
    throw ArgumentError('Expected publish or lookup');
  }
  final dht = MeshDht();
  final publish = args.single == 'publish';
  final snapshot = MeshRecord.snapshot;
  if (int.parse(ascii.decode(snapshot.value).split('\n').first) <=
      DateTime.now().millisecondsSinceEpoch ~/ 1000) {
    throw StateError('Expired snapshot');
  }
  try {
    final result = await dht.query(
      snapshot.seq,
      publish: publish ? snapshot : null,
    );
    stdout.writeln(
      'Signed record found: ${result.record != null}, acknowledged puts: ${result.puts}',
    );
    if (publish ? result.puts == 0 : result.record == null) exitCode = 1;
  } finally {
    dht.close();
  }
}
