import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/crypto/blake3.dart';
import 'package:xveil/data/identity/veil_identity.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/sovereign_identity_material.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/state/group_service.dart' show NativeGroupSigner;
import 'package:xveil/state/yggdrasil_binding.dart';
import 'package:xveil/state/group_crypto.dart';

void main() {
  final dylib = Platform.environment['VEIL_FFI_DYLIB'];
  final skip = dylib == null || dylib.isEmpty
      ? 'set VEIL_FFI_DYLIB to libveilclient_ffi'
      : false;

  test(
    'a Yggdrasil offer requires current hybrid delegation and its intended recipient',
    () async {
      final lib = DynamicLibrary.open(dylib!);
      Future<({YggdrasilBinding binding, Uint8List document})> profile(
        int index,
      ) async {
        final dir = await Directory.systemTemp.createTemp('xveil-ygg-binding-');
        addTearDown(() async => dir.delete(recursive: true));
        final toml = File(
          'test/native/fixtures/ratchet_state_identity_$index.toml',
        ).readAsStringSync();
        final phrase = veilGeneratePhrase()!;
        final credential = EmbeddedNode.createHybridSovereignBundle(
          phrase,
          lib: lib,
        );
        try {
          EmbeddedNode.provisionHybridSovereignIdentity(
            credential,
            phrase,
            veilDir: dir.path,
            instanceLabel: 'ygg-binding',
            nodeConfigToml: toml,
            lib: lib,
          );
        } finally {
          credential.fillRange(0, credential.length, 0);
        }
        final files = await collectSovereignIdentity(dir.path);
        final document = files[kIdentityDocumentFile]!;
        final identity = NodeId(
          EmbeddedNode.identityDocumentNodeId(document, lib: lib),
        );
        final publicKey = EmbeddedNode.signMessage(
          toml,
          Uint8List(0),
          lib: lib,
        ).publicKey;
        expect(NodeId(blake3Hash(publicKey)), isNot(identity));
        return (
          binding: YggdrasilBinding(
            NativeGroupSigner(
              identityToml: toml,
              selfId: identity,
              selfPubKey: publicKey,
              lib: lib,
            ),
          ),
          document: document,
        );
      }

      final sender = await profile(0);
      final recipient = await profile(1);
      final document = sender.document;
      final identity = sender.binding.signer.selfId;
      Uint8List? heldDocument = document;
      setIdentityDocumentLookup((id) => id == identity ? heldDocument : null);
      addTearDown(() => setIdentityDocumentLookup(null));
      debugClearVerdicts();
      addTearDown(debugClearVerdicts);
      final device = NodeId(blake3Hash(sender.binding.signer.selfPubKey));
      final receiver = recipient.binding.signer.selfId;
      final receiverDevice = NodeId(
        blake3Hash(recipient.binding.signer.selfPubKey),
      );
      final other = NodeId.fromHex('cd' * 32);
      String offer(int port) => BootstrapInvite(
        publicKey: sender.binding.signer.selfPubKey,
        nonce: Uint8List(8),
        transport: 'tcp://[201::2]:$port',
      ).toUri();
      final now = DateTime.now();
      final issued = now.millisecondsSinceEpoch;
      final proof = sender.binding.sign(receiver, device.hex, issued, [
        offer(7900),
      ], true);
      bool accepts({
        Object? record,
        NodeId? localDevice,
        NodeId? owner,
        String? source,
        int? ts,
        int port = 7900,
        bool request = true,
        int age = 0,
      }) => recipient.binding.accepts(
        record ?? proof,
        owner ?? identity,
        localDevice ?? receiverDevice,
        source ?? device.hex,
        ts ?? issued,
        [offer(port)],
        request,
        now.add(Duration(milliseconds: age)),
      );
      expect(accepts(), isTrue);
      final directed = sender.binding.sign(receiverDevice, device.hex, issued, [
        offer(7900),
      ], true);
      expect(accepts(record: directed), isTrue);
      expect(accepts(record: directed, localDevice: other), isFalse);
      final elsewhere = sender.binding.sign(other, device.hex, issued, [
        offer(7900),
      ], true);
      expect(accepts(record: elsewhere), isFalse);
      expect(accepts(owner: other), isFalse);
      expect(accepts(source: other.hex), isFalse);
      expect(
        accepts(record: {...proof, 'to': other.hex}, localDevice: other),
        isFalse,
      );
      expect(accepts(ts: issued + 1), isFalse);
      expect(accepts(age: 120001), isFalse);
      expect(accepts(age: -30001), isFalse);
      expect(accepts(port: 7901), isFalse);
      expect(accepts(request: false), isFalse);
      expect(accepts(record: {...proof, 'sig': 'invalid'}), isFalse);
      heldDocument = null;
      expect(accepts(), isFalse);
      heldDocument = Uint8List.fromList(document)..[0] ^= 1;
      expect(accepts(), isFalse);
      heldDocument = document;
      expect(accepts(), isTrue);
    },
    skip: skip,
  );
}
