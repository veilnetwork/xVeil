// Only tool/mainline_udp_stand.py supplies the isolated library and UDP peers.
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/mainline_checkpoint.dart';
import 'package:xveil/data/node/ratchet_ffi.dart';
import 'package:xveil/data/node/remembered_peers.dart';
import 'package:xveil/data/node/rendezvous_settings.dart';
import 'package:xveil/data/node/veil_library.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/data/transport/veil_transport.dart';
import 'package:xveil/domain/chat.dart';

import 'support/isolated_chat.dart';

Future<void> exchange(
  DynamicLibrary lib,
  String dir,
  String phase,
  VeilFlutterTransport client,
  VeilFlutterTransport peer,
) async {
  final first = phase == 'cold';
  final stand = IsolatedChatStand(lib, const []);
  final a = FfiRatchetStateHandle.connect('$dir/i.sock', lib: lib);
  try {
    final b = FfiRatchetStateHandle.connect('$dir/j.sock', lib: lib);
    try {
      final left = await stand.chat(
        client,
        '$dir/left.hv',
        BootstrapInvite.parse(await peer.createInvite()),
        reopen: !first,
      );
      try {
        final right = await stand.chat(
          peer,
          '$dir/right.hv',
          BootstrapInvite.parse(await client.createInvite()),
          reopen: !first,
        );
        try {
          final alice = client.deviceNodeId.hex;
          final bob = peer.deviceNodeId.hex;
          const queued = 'while UDP is offline';
          final marker = File('$dir/queued-id');
          if (phase == 'outage') {
            expect(
              (await client.peers()).where((p) => p.state == PeerState.active),
              isEmpty,
            );
            await left.service.sendText(peer.deviceNodeId, queued);
            final pending = (await left.store.loadMessages(
              bob,
            )).singleWhere((m) => m.body == queued);
            expect(
              pending.status,
              anyOf(MessageStatus.sending, MessageStatus.sent),
            );
            expect(
              await right.store.loadMessageById(alice, pending.id),
              isNull,
            );
            await marker.writeAsString(pending.id);
            return;
          }
          Future<void> receipt(
            String id,
            String text, {
            bool reply = false,
          }) async {
            final from = reply ? right : left, to = reply ? left : right;
            for (var n = 0; ; n++) {
              final received = await to.store.loadMessageById(
                reply ? bob : alice,
                id,
              );
              final sent = await from.store.loadMessageById(
                reply ? alice : bob,
                id,
              );
              if (received?.body == text &&
                  sent?.status == MessageStatus.delivered) {
                expect(received!.direction, MessageDirection.incoming);
                return;
              }
              if (n >= 200) {
                fail('Missing message or recipient receipt for $text');
              }
              await Future<void>.delayed(const Duration(milliseconds: 100));
            }
          }

          if (!first) {
            final id = await marker.readAsString();
            expect((await left.store.loadMessageById(bob, id))?.body, queued);
            await left.service.reconcileOnConnect();
            await receipt(id, queued);
          }
          final from = first ? left : right;
          final recipient = (first ? peer : client).deviceNodeId;
          final text = first
              ? 'before router shutdown'
              : 'after process restart';
          await from.service.sendText(recipient, text);
          final sent = (await from.store.loadMessages(
            recipient.hex,
          )).singleWhere((m) => m.body == text);
          await receipt(sent.id, text, reply: !first);
          final lhs = await left.store.loadMessages(peer.deviceNodeId.hex);
          final rhs = await right.store.loadMessages(client.deviceNodeId.hex);
          expect(lhs, hasLength(first ? 1 : 3));
          expect(rhs, hasLength(lhs.length));
          final ids = lhs.map((m) => m.id).toSet();
          expect(ids, hasLength(lhs.length));
          expect(rhs.map((m) => m.id).toSet(), ids);
        } finally {
          await right.close();
        }
      } finally {
        await left.close();
      }
    } finally {
      b?.close();
    }
  } finally {
    a?.close();
  }
}

Future<VeilFlutterTransport> connect(String endpoint) async {
  for (var n = 0; ; n++) {
    try {
      return await VeilFlutterTransport.connect(endpoint);
    } catch (_) {
      if (n >= 30) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
}

void main() {
  final env = Platform.environment;
  test(
    'embedded Mainline lookup and announcement across process restart',
    () async {
      final lib = verifiedVeilLibrary(
        lib: DynamicLibrary.open(env['VEIL_FFI_DYLIB']!),
      );
      expect(
        lib.lookupFunction<Uint32 Function(), int Function()>(
          'xv_mainline_loopback_only',
        )(),
        1,
      );
      final dir = env['XV_DHT_PROFILE']!;
      final phase = env['XV_DHT_PHASE']!;
      final first = phase == 'cold';
      final proof = File('$dir/announced');
      expect(proof.existsSync(), isFalse);
      final store = HiddenVolumeStorage.async(
        workerSpaceOpener('$dir/test.hv'),
      );
      expect(
        await store.open(password: 'local-udp-only', createIfMissing: first),
        isTrue,
      );
      try {
        if (first) {
          await store.saveNodeConfig(
            await File(
              'test/native/fixtures/ratchet_state_identity_0.toml',
            ).readAsString(),
          );
        }
        final identity = (await store.loadNodeConfig())!;
        final scope = rememberedPeerScope(const RendezvousSettings())!;
        final checkpoint = (await MainlineCheckpoint.open(store, scope))!;
        final expected = '198.51.100.2:${env["XV_DHT_CONTACT"]}';
        void verify(String? snapshot) {
          final row = (jsonDecode(snapshot!) as List).single as List;
          expect(row, hasLength(2));
          expect(row.first, expected);
          expect(row.last, isA<int>());
        }

        final psk = await File(
          '$dir/fixture.b64',
        ).writeAsString(base64Encode(List.filled(32, 42)));
        final listener = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final port = listener.port;
        await listener.close();
        await File('$dir/peer').writeAsString('$port');
        final other = EmbeddedNode.startDeferred('$dir/b.sock', lib: lib);
        addTearDown(() async {
          expect(
            await other.stopAsync(budget: const Duration(seconds: 60)),
            isTrue,
          );
        });
        await other.applyConfigAsync(
          EmbeddedNode.composeConfig(
            identityToml: await File(
              'test/native/fixtures/ratchet_state_identity_1.toml',
            ).readAsString(),
            listenTransport: 'obfs4-tcp://127.0.0.1:$port',
            ipcSocket: '$dir/j.sock',
            adminSocket: '$dir/b.sock',
            useBundledSeeds: false,
            obfs4PskFile: psk.path,
            meetingPoints: const [],
            lib: lib,
          ),
        );
        final peer = await connect('$dir/j.sock');
        addTearDown(peer.dispose);
        final node = EmbeddedNode.startDeferred('$dir/a.sock', lib: lib);
        try {
          expect(node.mainlineContacts(), isNull);
          if (first) {
            expect(checkpoint.initial, isNull);
          } else {
            verify(checkpoint.initial);
            expect(node.restoreMainlineContacts(checkpoint.initial!), isTrue);
          }
          // Opt in for the test only. The listener binds to loopback.
          final config =
              EmbeddedNode.composeConfig(
                    identityToml: identity,
                    listenTransport: 'tcp://127.0.0.1:0',
                    ipcSocket: '$dir/i.sock',
                    adminSocket: '$dir/a.sock',
                    useBundledSeeds: false,
                    meetingPoints: const ['dht_bit_torrent'],
                    meetingPolicy: 'always',
                    obfs4PskFile: psk.path,
                    lib: lib,
                  )
                  .replaceFirst('[global]\n', '[global]\nbootstrap = true\n')
                  .replaceFirst(
                    '[[listen]]\n',
                    '[[listen]]\nadvertise = "tcp://203.0.113.3:19000"\n',
                  );
          expect(config.contains('bootstrap = true'), isTrue);
          expect(
            config.contains('advertise = "tcp://203.0.113.3:19000"'),
            isTrue,
          );
          expect(config.contains('mainline_seeds = ["'), isFalse);
          await node.applyConfigAsync(config);
          checkpoint.start(node.mainlineContacts);
          try {
            final outage = phase == 'outage';
            final event = outage ? File(env['XV_DHT_DNS_LOG']!) : proof;
            for (var n = 0; n < 300 && !event.existsSync(); n++) {
              await Future<void>.delayed(const Duration(milliseconds: 100));
            }
            expect(
              event.existsSync(),
              isTrue,
              reason: 'missing DNS fallback or fresh UDP announce',
            );
            verify(node.mainlineContacts());
            final client = await connect('$dir/i.sock');
            try {
              for (var n = 0; !outage; n++) {
                final live = (await client.peers()).where(
                  (p) => p.state == PeerState.active,
                );
                if (live.isNotEmpty) {
                  expect(live.single.nodeId, peer.deviceNodeId);
                  break;
                }
                if (n >= 100) {
                  fail('DHT contact did not reach the advertised Veil peer');
                }
                await Future<void>.delayed(const Duration(milliseconds: 100));
              }
              await exchange(lib, dir, phase, client, peer);
            } finally {
              await client.dispose();
            }
          } finally {
            await checkpoint.close();
          }
          verify(checkpoint.initial);
        } finally {
          expect(
            await node.stopAsync(budget: const Duration(seconds: 60)),
            isTrue,
          );
        }
      } finally {
        await store.close();
      }
    },
    skip: env['XV_DHT_PROFILE'] == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
