import 'dart:io';
import 'package:xveil/data/node/mesh_dht.dart';

Future<void> main(List<String> args) async {
  final updates = args.isNotEmpty && args.first.endsWith("-updates");
  final lookup =
      args.length == 1 && args.first == (updates ? 'lookup-updates' : 'lookup');
  final publish =
      args.length == 3 &&
      args.first == (updates ? 'announce-updates' : 'announce') &&
      args.last == '--public-ip';
  final port = publish ? int.tryParse(args[1]) : null;
  if (!lookup && (port == null || port < 1024 || port > 65535)) {
    stderr.writeln(
      'Use lookup[-updates] or announce[-updates] <public TCP port 1024-65535> --public-ip. Only announce your own listening node. This exposes your public IP.',
    );
    exitCode = 64;
    return;
  }
  final dht = MeshDht();
  try {
    final result = await dht.query(
      updates ? "xveil-desktop-releases-v1" : meshTopic,
      announcePort: port,
    );
    stdout.writeln(
      'Candidates: ${result.peers.length}, DHT replies: ${result.contacts.length}, announcements: ${result.announcements}',
    );
    if (result.contacts.isEmpty || publish && result.announcements == 0) {
      exitCode = 1;
    }
  } finally {
    dht.close();
  }
}
