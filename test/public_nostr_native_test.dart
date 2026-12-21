import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/veil_library.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/nostr_mail.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/nostr_chat.dart';

import 'support/isolated_chat.dart';
import 'support/mesh_calls.dart' show exerciseGroupChat;

void main() {
  final relay = Platform.environment['XV_PUBLIC_NOSTR_TEST_WSS'];
  test(
    'disposable profiles exchange sealed chat and group posts on one WSS relay',
    () async {
      expect(relay!, matches(RegExp(r'^wss://[a-z0-9.-]+[.][a-z]+$')));
      final lib = verifiedVeilLibrary(
        lib: DynamicLibrary.open(Platform.environment['VEIL_FFI_DYLIB']!),
      );
      final events = NostrMailEvents.load(library: lib)!;
      final stand = IsolatedChatStand(lib, ['201::1', '201::2']);
      // Never use the committed identities or a personal profile on a public relay.
      final dir = await Directory.systemTemp.createTemp('xv-disposable-');
      addTearDown(() => dir.delete(recursive: true));
      final keys = <String>[];
      for (final i in [0, 1]) {
        final file = File('${dir.path}/$i.toml');
        await file.writeAsString(EmbeddedNode.mineConfig(0, lib: lib));
        keys.add(file.path);
      }
      Future<void> until(String stage, Future<bool> Function() ready) async {
        final watch = Stopwatch()..start();
        while (!await ready()) {
          if (watch.elapsed.inSeconds >= 90) fail('No confirmation for $stage');
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
        stdout.writeln('Disposable WSS passed $stage');
      }

      Future<void> runPair() async {
        final nodes = [
          for (final i in [0, 1])
            await stand.start(i, identityFixture: keys[i]),
        ];
        final ids = nodes.map((n) => n.invite.nodeId).toList();
        final code = NostrChatCode.create(ids.first, ids.last);
        final paths = nodes.map((n) => n.path).toList();
        for (final reopen in [false, true]) {
          if (reopen) {
            for (final i in [0, 1]) {
              nodes[i] = await stand.start(i, identityFixture: keys[i]);
              expect(nodes[i].invite.nodeId, ids[i]);
            }
          }
          final chats = [
            for (final i in [0, 1])
              await stand.chatWithId(
                nodes[i].client,
                paths[i],
                ids[1 - i],
                reopen: reopen,
              ),
          ];
          if (!reopen) {
            final peer = nodes.last.invite;
            await nodes.first.client.joinP2PEndpoint(
              BootstrapInvite(
                publicKey: peer.publicKey,
                nonce: peer.nonce,
                algo: peer.algo,
                transport: 'tcp://[::1]:${nodes.last.port}',
              ).toUri(),
            );
            await until(
              'loopback pairing',
              () async =>
                  await nodes.first.client.mailboxPeerAdmitted(ids.last) &&
                  await nodes.last.client.mailboxPeerAdmitted(ids.first),
            );
          }
          for (final i in [0, 1]) {
            final node = nodes[i];
            final chat = chats[i];
            final mail = NostrChats(
              ids[i],
              chat.store,
              node.client,
              chat.service,
              events,
              node.handle,
            );
            addTearDown(mail.close);
            expect(await mail.ready, isTrue);
            final other = ids[1 - i];
            if (!reopen) {
              expect(
                await mail.save(other, (
                  code: code,
                  urls: relay,
                  alongsideRelays: false,
                  groups: true,
                  endpoints: false,
                )),
                isTrue,
              );
            }
            expect(mail.settings(other)?.groups, isTrue);
            expect(mail.hasCheckpoint(other), isTrue);
            if (!reopen) mail.close();
          }
          if (!reopen) {
            for (final chat in chats) {
              await chat.close();
            }
            for (final node in nodes) {
              await node.stop();
            }
            continue;
          }
          Future<void> isolated() async {
            for (final node in nodes) {
              expect(
                (await node.client.mailboxPeers()).where((p) => p.isActive),
                isEmpty,
              );
            }
          }

          await isolated();
          await chats.first.service.sendText(ids.last, 'WSS receipt test');
          await until('private message and receipt', () async {
            final incoming = await chats.last.store.loadMessages(ids.first.hex);
            if (incoming.isEmpty) return false;
            final sent = (await chats.first.store.loadMessages(
              ids.last.hex,
            )).single;
            expect(incoming.single.id, sent.id);
            expect(incoming.single.body, 'WSS receipt test');
            return sent.status == MessageStatus.delivered;
          });
          final groups = [
            for (final i in [0, 1])
              await stand.groups(
                i,
                ids[i],
                nodes[i].client,
                chats[i].store,
                chats[i].service,
                identityFixture: keys[i],
              ),
          ];
          final gid = await exerciseGroupChat(
            groups.first,
            groups.last,
            ids.last,
            until,
          );
          await until('empty outboxes', () async {
            for (final chat in chats) {
              if ((await chat.store.pendingOutboxFrames()).isNotEmpty) {
                return false;
              }
            }
            return true;
          });
          await isolated();
          final posts = await groups.first.messagesOf(gid);
          expect(posts, hasLength(2));
          expect(
            (await groups.last.messagesOf(gid)).map((m) => m.ref),
            unorderedEquals(posts.map((m) => m.ref)),
          );
        }
      }

      await runPair();
    },
    skip: relay == null,
    timeout: const Timeout(Duration(minutes: 9)),
  );
}
