import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/veil_library.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/nostr_mail.dart';
import 'package:xveil/data/transport/veil_addressing.dart';
import 'package:xveil/state/nostr_chat.dart';

import 'support/isolated_chat.dart';

// Compare the public key itself. A republished certificate can change
// timestamps or signatures even when no key rotation occurred.
Uint8List publicKey(Uint8List checkpoint) {
  final records = jsonDecode(utf8.decode(checkpoint)) as List;
  expect(records, hasLength(3));
  final cert = base64.decode(records.last as String);
  // veil-proto MlKemKeyCert v2
  expect(cert.take(3), [0x4d, 0x43, 2]);
  final size = ByteData.sublistView(cert).getUint16(52);
  expect(size, 1184);
  return Uint8List.sublistView(cert, 54, 54 + size);
}

void main() {
  final path = Platform.environment['VEIL_FFI_DYLIB'];
  test(
    'live mailbox rotation keeps pending mail readable across a direct session',
    () async {
      final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(path!));
      final stand = IsolatedChatStand(lib, ['201::1', '201::2']);
      final a = await stand.start(0);
      // Pick a normal-length period whose next boundary is close. No clock
      // adjustment, reduced overlap or special runtime build.
      int now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final start = now();
      final period = Iterable.generate(
        86401,
        (i) => 8 * 86400 + i,
      ).firstWhere((p) => (-start) % p >= 25 && (-start) % p <= 120);
      final boundary = start + (-start) % period;
      debugPrint('Mailbox period $period, next epoch in ${boundary - start}s');
      final b = await stand.start(1, mailboxPeriodSeconds: period);
      final bob = b.invite.nodeId;
      final alice = a.invite.nodeId;
      final chat = await stand.chat(a.client, a.path, b.invite);
      var admissions = 0;
      final sub = a.client.overlaySessionAdmissions.listen((_) => admissions++);
      addTearDown(sub.cancel);
      await a.client.joinP2PEndpoint(
        BootstrapInvite(
          publicKey: b.invite.publicKey,
          nonce: b.invite.nonce,
          algo: b.invite.algo,
          transport: 'tcp://[::1]:${b.port}',
        ).toUri(),
      );
      Future<bool> direct() async =>
          await a.client.mailboxPeerAdmitted(bob) &&
          await b.client.mailboxPeerAdmitted(alice);
      for (var i = 0; i < 100 && !await direct(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(await direct(), isTrue);
      final routes = NostrChats(
        alice,
        chat.store,
        a.client,
        chat.service,
        NostrMailEvents.load(library: lib)!,
        a.handle,
      );
      addTearDown(routes.close);
      expect(
        await routes.save(bob, (
          code: NostrChatCode.create(alice, bob),
          urls: 'wss://127.0.0.1:1',
          alongsideRelays: false,
          groups: false,
          endpoints: false,
        )),
        isTrue,
      );
      final sender = a.client.mailboxCrypto();
      final recipient = b.client.mailboxCrypto();
      Future<Uint8List> seal(int value) => sender.seal(
        recipient: bob,
        appId: chatAppIdFor(bob),
        endpointId: veilChatEndpointId,
        data: Uint8List.fromList([value]),
      );
      final pending = await seal(1);
      final initial = publicKey(a.handle!.nostrCheckpoint(bob.bytes)!);
      expect(now(), lessThan(boundary));
      final generation = chat.service.overlayGeneration;
      Uint8List? current;
      while (now() < boundary + 150) {
        await Future<void>.delayed(const Duration(seconds: 5));
        expect(await direct(), isTrue);
        if (now() < boundary) continue;
        final blob = await seal(2);
        if (!listEquals(
          initial,
          publicKey(a.handle!.nostrCheckpoint(bob.bytes)!),
        )) {
          current = blob;
          break;
        }
      }
      expect(current, isNotNull, reason: 'No new mailbox key on the live path');
      for (final (blob, value) in [(current!, 2), (pending, 1)]) {
        final opened = await recipient.open(blob: blob, ourCertVersion: 0);
        expect(opened.verifiedSender, alice);
        expect(opened.data, [value]);
      }
      final rotated = publicKey(a.handle!.nostrCheckpoint(bob.bytes)!);
      var persisted = false;
      for (var i = 0; i < 45; i++) {
        final saved = await chat.store.loadFile(
          'nostr:peer.v1.${bob.hex}',
          maxBytes: 131072,
        );
        if (saved != null && listEquals(rotated, publicKey(saved))) {
          persisted = true;
          break;
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      expect(
        persisted,
        isTrue,
        reason: 'Poller did not persist the new certificate',
      );
      expect(admissions, lessThanOrEqualTo(1));
      expect(chat.service.overlayGeneration, generation);
      expect(await direct(), isTrue);
      await sub.cancel();
      routes.close();
      await chat.close();
      await a.stop();

      // A fresh node with no peers must be able to seal for the rotated
      // recipient from the encrypted profile alone.
      final fresh = await stand.start(0);
      expect(fresh.invite.nodeId, alice);
      final resumed = await stand.chat(
        fresh.client,
        a.path,
        b.invite,
        reopen: true,
      );
      final restored = NostrChats(
        alice,
        resumed.store,
        fresh.client,
        resumed.service,
        NostrMailEvents.load(library: lib)!,
        fresh.handle,
      );
      addTearDown(restored.close);
      expect(await restored.ready, isTrue);
      expect(restored.hasCheckpoint(bob), isTrue);
      // Restored records are offline candidates. They are not a fresh
      // live resolution, so compare the profile and exercise the seal below.
      final saved = await resumed.store.loadFile(
        'nostr:peer.v1.${bob.hex}',
        maxBytes: 131072,
      );
      expect(saved, isNotNull);
      expect(publicKey(saved!), rotated);
      expect((await fresh.client.peers()).where((p) => p.isActive), isEmpty);
      final offline = await fresh.client.mailboxCrypto().seal(
        recipient: bob,
        appId: chatAppIdFor(bob),
        endpointId: veilChatEndpointId,
        data: Uint8List.fromList([3]),
      );
      expect((await fresh.client.peers()).where((p) => p.isActive), isEmpty);
      final opened = await recipient.open(blob: offline, ourCertVersion: 0);
      expect(opened.verifiedSender, alice);
      expect(opened.data, [3]);
    },
    skip:
        path == null || Platform.environment['HIDDEN_VOLUME_FFI_DYLIB'] == null,
    timeout: const Timeout(Duration(minutes: 6)),
  );
}
