import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/core/log.dart';
import 'package:xveil/data/identity/veil_identity.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/hv_native.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/data/transport/veil_native.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/messaging_core.dart';
import 'package:xveil/state/ratchet_persistence.dart';

Future<void> until(String stage, Future<bool> Function() check) async {
  final watch = Stopwatch()..start();
  while (!await check()) {
    if (watch.elapsed.inSeconds > 35) throw TimeoutException(stage);
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  stdout.writeln('PASS $stage');
}

void main() {
  final env = Platform.environment;
  test(
    'Chrome WASM and native xVeil via stock loopback Veil',
    () async {
      final path = env['VEIL_FFI_DYLIB']!;
      expect(ensureVeilClientLoaded(dylibPath: path), isTrue);
      expect(ensureHiddenVolumeLoaded(), isTrue);
      final root = await Directory.systemTemp.createTemp('browser-pair-');
      final previous = devLogDirectoryOverride;
      devLogDirectoryOverride = root.path;
      addTearDown(() async {
        devLogDirectoryOverride = previous;
        await root.delete(recursive: true);
      });
      final storage = HiddenVolumeStorage.async(
        workerSpaceOpener('${root.path}/store.hv'),
      );
      addTearDown(storage.close);
      expect(
        await storage.open(
          password: 'browser-pair-test',
          createIfMissing: true,
        ),
        isTrue,
      );
      final port = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final number = port.port;
      port.close();
      final stack = await RealVeilStack.startDeniable(
        storage: storage,
        runtimeDirBase: '${root.path}/runtime',
        lib: DynamicLibrary.open(path),
        listenPort: number,
        identityPhrase: veilGeneratePhrase()!,
        useBundledSeeds: false,
        meetingPoints: const [],
        bootstrapPeers: [
          BootstrapPeerCfg(
            transport: 'ws://127.0.0.1:18088/ws',
            publicKey: env['PAIR_PK']!,
            nonce: env['PAIR_NONCE']!,
          ),
        ],
      );
      addTearDown(stack.dispose);
      final transport = stack.transport as VeilFlutterTransport;
      final id = stack.myInvite.nodeId;
      final messaging = MessagingService(transport, storage, anonymous: false)
        ..ratchet = ratchetPersistenceFor(stack, storage)
        ..selfIdentityHex = () async => id.hex;
      final tap = transport.messages().listen(
        (m) => stdout.writeln(
          'native inbound ${WireEnvelope.decode(m.payload).kind} ${m.provenance}',
        ),
      );
      addTearDown(tap.cancel);
      messaging.start();
      addTearDown(messaging.dispose);
      await until(
        'native connected',
        () async => (await transport.peers()).any((p) => p.isActive),
      );
      final process = await Process.start(
        'node',
        ['test/chrome.js'],
        workingDirectory: 'browser',
        environment: {
          'PAIR_TARGET': id.hex,
          'PAIR_INVITE': stack.myInvite.toUri(),
          'PAIR_ID': '${root.path}/browser-id',
          'VEIL_NATIVE_TEST': '1',
        },
      );
      final done = process.exitCode;
      process.stdout.transform(systemEncoding.decoder).listen(stdout.write);
      process.stderr.transform(systemEncoding.decoder).listen(stdout.write);
      addTearDown(() async {
        process.kill();
        await done;
      });
      final target = File('${root.path}/browser-id');
      await until(
        'browser published',
        () async => await target.exists() && await target.length() == 64,
      );
      final peer = NodeId.fromHex(await target.readAsString());
      final invite = BootstrapInvite.parse(
        await File('${target.path}.invite').readAsString(),
      );
      expect(invite.nodeId, peer);
      expect(invite.transport, isNull);
      expect(invite.nonce, isEmpty);
      await until(
        'invitation',
        () async =>
            (await storage.getContact(peer))?.status ==
            ContactStatus.pendingIncoming,
      );
      await messaging.acceptContact(peer);
      await until(
        'browser text',
        () async => (await storage.loadMessages(peer.hex)).any(
          (m) =>
              m.body == 'Hello from Chrome' &&
              m.direction == MessageDirection.incoming,
        ),
      );
      await messaging.sendText(peer, 'Hello from native');
      await until(
        'delivery receipt',
        () async => (await storage.loadMessages(peer.hex)).any(
          (m) =>
              m.body == 'Hello from native' &&
              m.status == MessageStatus.delivered,
        ),
      );
      final messageId = (await storage.loadMessages(
        peer.hex,
      )).firstWhere((m) => m.body == 'Hello from native').id;
      await until(
        'browser reaction',
        () async =>
            (await messaging.loadReactions(peer.hex))[messageId]?[peer.hex] ==
            '🔥',
      );
      await messaging.sendReaction(peer, messageId, '👍');
      await until(
        'browser reaction removal',
        () async =>
            (await messaging.loadReactions(peer.hex))[messageId]?[peer.hex] ==
            null,
      );
      await messaging.sendReaction(peer, messageId, '');
      final sample = Uint8List.fromList(List.generate(131072, (i) => i % 256));
      await until('browser file', () async {
        for (final m in await storage.loadMessages(peer.hex)) {
          if (m.fileName == 'browser.bin' && m.fileId != null) {
            expect(await storage.loadFile(m.fileId!), orderedEquals(sample));
            return true;
          }
        }
        return false;
      });
      await messaging.sendFile(peer, sample, 'native.bin');
      await until(
        'file receipt',
        () async => (await storage.loadMessages(peer.hex)).any(
          (m) =>
              m.fileName == 'native.bin' && m.status == MessageStatus.delivered,
        ),
      );
      final large = Uint8List.fromList(List.generate(280017, (i) => i % 251));
      await messaging.sendFile(peer, large, 'native-large.bin');
      String? cid;
      await until('browser manifest', () async {
        for (final m in await storage.loadMessages(peer.hex)) {
          if (m.fileName == 'browser-large.bin')
            cid = m.fileContentId ?? m.fileId;
        }
        return cid != null;
      });
      if (!await storage.hasFile(cid!)) {
        await messaging.downloadContent(peer, cid!);
      }
      await until(
        'verified browser content',
        () async => storage.hasFile(cid!),
      );
      expect(await storage.loadFile(cid!), orderedEquals(large));
      await File('${target.path}.complete').writeAsString('ok');
      expect(await done.timeout(const Duration(seconds: 45)), 0);
    },
    skip: env['XVEIL_WEB_PAIR'] != '1',
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
