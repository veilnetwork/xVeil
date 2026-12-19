import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' as crypto;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:veil_flutter/veil_flutter.dart' as veil;
import 'package:xveil/core/ids.dart';
import 'package:xveil/core/log.dart';
import 'package:xveil/crypto/blake3.dart';
import 'package:xveil/data/node/device_delegation_health.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/identity_config_fields.dart';
import 'package:xveil/data/node/publication_time.dart';
import 'package:xveil/data/node/publication_time_checkpoint.dart';
import 'package:xveil/data/node/sovereign_identity_material.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/domain/group_call.dart';
import 'package:xveil/domain/group_message.dart';
import 'package:xveil/domain/identity.dart';
import 'package:xveil/features/settings/device_delegation_renewal.dart';
import 'package:xveil/features/settings/sovereign_secret_dialog.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/device_delegation_health.dart';
import 'package:xveil/state/group_crypto.dart';
import 'package:xveil/state/group_service_providers.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/trusted_device_renewal.dart';

import '../e2e/e2e_env.dart' show freePort;
import '../support/fake_hv_container.dart';

/// The native node and profile storage are real. Only the platform keychain
/// is represented by an isolated in-memory vault; a Flutter widget test has
/// no native platform plugin and must not touch a real user's keychain.
class _FixtureVault extends TrustedRenewalVault {
  final keys = <String, String>{};

  @override
  Future<String?> read(String id) async => keys[id];
  @override
  Future<void> write(String id, String value) async => keys[id] = value;
  @override
  Future<void> delete(String id) async => keys.remove(id);
}

class _FixtureApp extends AppController {
  _FixtureApp(this.owner);
  final NodeId owner;

  @override
  AppState build() =>
      AppState(AppPhase.ready, identity: Identity(nodeId: owner));
}

Future<String> _servePublicationTime(
  List<ServerSocket> servers,
  List<Future<void>> responders, {
  required bool agreeing,
  int agreeingOffset = 35,
  int replies = 3,
}) async {
  final witnesses = <Map<String, String>>[];
  final scope = Uint8List.fromList(List.filled(32, 83));
  final ed25519 = crypto.Ed25519();
  for (var index = 0; index < 3; index++) {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    servers.add(server);
    final key = await ed25519.newKeyPairFromSeed(List.filled(32, index + 1));
    final public = (await key.extractPublicKey()).bytes;
    witnesses.add({
      'address': '127.0.0.1:${server.port}',
      'public_key': hexOfBytes(Uint8List.fromList(public)),
    });
    final reportedOffset = agreeing
        ? (index == 2 ? agreeingOffset + 3650 * 86400 : agreeingOffset)
        : index * 86400;
    responders.add(() async {
      final socket = await server.first;
      try {
        final request = await socket.expand((chunk) => chunk).take(64).toList();
        expect(request.length, 64);
        expect(request.sublist(0, 32), scope);
        if (index >= replies) return;
        final unix = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final fields = ByteData(10)
          ..setUint64(0, unix + reportedOffset)
          ..setUint16(8, 1);
        final clock = fields.buffer.asUint8List();
        final digest = blake3DeriveKey(
          'veil/identity/publication-time/v1',
          Uint8List.fromList([...request, ...clock]),
        );
        final signature = await ed25519.sign(digest, keyPair: key);
        socket.add([...public, ...clock, ...signature.bytes]);
        await socket.flush();
      } finally {
        await socket.close();
      }
    }());
  }
  return jsonEncode({'scope': hexOfBytes(scope), 'witnesses': witnesses});
}

void main() {
  final dylib = Platform.environment['VEIL_FFI_DYLIB'];
  final hv = Platform.environment['XVEIL_HV_DYLIB'];
  final skip = dylib == null || hv == null;

  for (final offset in [-3650 * 86400, 3650 * 86400]) {
    test(
      'device document delegation, adoption and revocation at offset $offset',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'device-doc-witness-',
        );
        addTearDown(() => root.delete(recursive: true));
        final servers = <ServerSocket>[];
        final responders = <Future<void>>[];
        addTearDown(() => Future.wait(servers.map((server) => server.close())));
        Future<String> witnesses({bool agreeing = true}) =>
            _servePublicationTime(
              servers,
              responders,
              agreeing: agreeing,
              agreeingOffset: offset,
            );
        final lib = DynamicLibrary.open(dylib!);
        final source = FakeHvContainer().storage();
        final target = FakeHvContainer().storage();
        final phrase = veil.generateMasterPhrase();
        final targetConfig = EmbeddedNode.configFromPhrase(
          veil.generateMasterPhrase(),
          difficulty: 4,
          lib: lib,
        );
        final targetKey = identityConfigFields(targetConfig)!.publicKey;
        final targetId = blake3Hash(targetKey);
        expect(
          await source.open(password: 'source', createIfMissing: true),
          isTrue,
        );
        addTearDown(source.close);
        expect(
          await target.open(password: 'target', createIfMissing: true),
          isTrue,
        );
        addTearDown(target.close);
        await source.saveNodeConfig(
          EmbeddedNode.configFromPhrase(phrase, difficulty: 4, lib: lib),
        );
        await target.saveNodeConfig(targetConfig);
        final originalPins = await witnesses();
        final original = (await RealVeilStack.ensureSovereignIdentity(
          source,
          stagingBase: root.path,
          identityPhrase: phrase,
          publicationTimeConfig: originalPins,
        ))![kIdentityDocumentFile]!;
        // A brief outage between initial provisioning and pairing. A
        // different witness set cannot use the original network evidence.
        await Future.wait(responders).timeout(const Duration(seconds: 5));
        await Future.wait(servers.map((server) => server.close()));
        servers.clear();
        Future<DeviceDelegation> delegate(String config) =>
            RealVeilStack.delegateDeviceIntoDocument(
              source,
              stagingBase: root.path,
              secret: phrase,
              devicePubkey: targetKey,
              publicationTimeConfig: config,
            );
        final nodeId = EmbeddedNode.identityDocumentNodeId(original);
        expect(
          await delegate(await witnesses(agreeing: false)),
          DeviceDelegation.failed,
        );
        expect(await RealVeilStack.storedSovereignDocument(source), original);
        expect(await delegate(originalPins), DeviceDelegation.delegated);
        final delegated = (await RealVeilStack.storedSovereignDocument(
          source,
        ))!;
        final window = EmbeddedNode.localDelegationCalendarWindow(
          document: delegated,
          nodeId: nodeId,
          publicKey: targetKey,
        );
        expect(
          window.validUntilUnix,
          closeTo(
            DateTime.now().millisecondsSinceEpoch ~/ 1000 + offset + 30 * 86400,
            5,
          ),
        );
        final author = NodeId(nodeId);
        final group = NodeId(Uint8List(32));
        Uint8List currentDocument = delegated;
        addTearDown(
          registerIdentityDocumentLookup(
            (identity) => identity == author ? currentDocument : null,
          ),
        );
        final wall = DateTime.now().millisecondsSinceEpoch;
        final witnessed = (
          earliestUnix: wall ~/ 1000 + offset - 2,
          latestUnix: wall ~/ 1000 + offset + 26,
        );
        VerifiedDelegationTime? interval = witnessed;
        final edit = Uint8List.fromList([1, 2, 3]);
        final signed = EmbeddedNode.signMessage(targetConfig, edit);
        bool acceptEditor(Uint8List held) => verifyEditorDocument(
          held: held,
          supplied: delegated,
          author: author,
          publicKey: targetKey,
          message: edit,
          signature: signed.signature,
          publicationTime: () => (interval: interval),
        );
        currentDocument = original;
        expect(acceptEditor(original), isTrue);
        interval = null;
        expect(acceptEditor(original), isFalse);
        interval = witnessed;
        edit[0] ^= 1;
        expect(acceptEditor(original), isFalse);
        edit[0] ^= 1;
        currentDocument = delegated;
        final signer = NativeGroupSigner(
          identityToml: targetConfig,
          selfId: author,
          selfPubKey: targetKey,
          publicationTime: () => (interval: interval),
        );
        final wrongSenderClock = wall + 2 * offset * 1000;
        final post = signer.signMessage(
          GroupMessage(
            groupId: group,
            author: author,
            seq: 1,
            prevHash: '',
            body: 'fixture',
            policyVersion: 1,
            createdAtMs: wrongSenderClock,
            signature: Uint8List(0),
          ),
        );
        final control = signer.signControl(
          ControlEntry(
            groupId: group,
            author: author,
            seq: 1,
            prevHash: '',
            op: ControlOp.addMember,
            target: NodeId(targetId),
            role: GroupRole.member,
            policyVersion: 1,
            createdAtMs: wrongSenderClock,
            signature: Uint8List(0),
          ),
        );
        final signal = signer.signCallSignal(
          GroupCallSignal(
            groupId: group,
            callId: 'clock-stand',
            author: author,
            membershipEpoch: 1,
            type: GroupCallSignalType.heartbeat,
            sentAtMs: wrongSenderClock,
            nonce: '000000000000000000000001',
            signature: Uint8List(0),
            authorPubKey: targetKey,
          ),
        );
        expect(verifyGroupMessage(post), isFalse);
        expect(signer.verifyMessage(post), isTrue);
        expect(signer.verifyControlAt(control, wall ~/ 1000), isTrue);
        expect(signer.verifyControlAt(control, -1), isTrue);
        expect(signer.verifyCallSignal(signal), isTrue);
        final checks = debugNativeVerifications;
        interval = null;
        expect(signer.verifyMessage(post), isFalse);
        interval = (
          earliestUnix: window.validUntilUnix - 1,
          latestUnix: window.validUntilUnix + 1,
        );
        expect(signer.verifyMessage(post), isFalse);
        expect(signer.verifyControlAt(control, wall ~/ 1000), isFalse);
        expect(signer.verifyCallSignal(signal), isFalse);
        interval = witnessed;
        expect(signer.verifyMessage(post), isTrue);
        expect(signer.verifyCallSignal(signal), isTrue);
        expect(
          debugNativeVerifications,
          checks,
          reason:
              'time changes recompute the decision from cached signed bounds',
        );

        Future<SovereignDocumentAdoption> adopt(
          Uint8List document,
          String config,
        ) => RealVeilStack.adoptSovereignDocument(
          target,
          stagingBase: root.path,
          document: document,
          publicationTimeConfig: config,
        );
        await expectLater(
          adopt(delegated, await witnesses(agreeing: false)),
          throwsA(isA<PublicationTimeUnavailable>()),
        );
        expect(await RealVeilStack.storedSovereignDocument(target), isNull);
        expect(
          await adopt(delegated, await witnesses()),
          SovereignDocumentAdoption.adopted,
        );
        expect(await RealVeilStack.storedSovereignDocument(target), delegated);

        Future<DocumentRevocation> revoke(Uint8List deviceId, String config) =>
            RealVeilStack.revokeDeviceFromDocument(
              source,
              stagingBase: root.path,
              secret: phrase,
              deviceId: deviceId,
              publicationTimeConfig: config,
            );
        final unrelatedDevice = blake3Hash(Uint8List(32));
        expect(
          await revoke(unrelatedDevice, await witnesses()),
          DocumentRevocation.tombstoned,
        );
        final amended = (await RealVeilStack.storedSovereignDocument(source))!;
        expect(
          await adopt(amended, await witnesses()),
          SovereignDocumentAdoption.adopted,
        );
        final merged = (await RealVeilStack.storedSovereignDocument(target))!;
        expect(
          EmbeddedNode.localDelegationCalendarWindow(
            document: merged,
            nodeId: nodeId,
            publicKey: targetKey,
          ).validUntilUnix,
          greaterThanOrEqualTo(window.validUntilUnix),
        );
        expect(
          await adopt(delegated, await witnesses()),
          SovereignDocumentAdoption.alreadyHeld,
        );
        expect(await RealVeilStack.storedSovereignDocument(target), merged);
        expect(
          await revoke(targetId, await witnesses(agreeing: false)),
          DocumentRevocation.failed,
        );
        expect(await RealVeilStack.storedSovereignDocument(source), amended);
        expect(
          await revoke(targetId, await witnesses()),
          DocumentRevocation.tombstoned,
        );
        final revoked = (await RealVeilStack.storedSovereignDocument(source))!;
        currentDocument = revoked;
        expect(acceptEditor(revoked), isFalse);
        expect(signer.verifyMessage(post), isFalse);
        expect(signer.verifyCallSignal(signal), isFalse);
        expect(
          EmbeddedNode.identityDocumentDeviceRevoked(
            document: revoked,
            nodeId: nodeId,
            deviceId: targetId,
            localDocument: true,
          ),
          isTrue,
        );
        expect(revoked, isNot(delegated));
        expect(
          () => EmbeddedNode.localDelegationCalendarWindow(
            document: revoked,
            nodeId: nodeId,
            publicKey: targetKey,
          ),
          throwsA(isA<OwnDeviceRevocationDocumentUnavailable>()),
        );
        await expectLater(
          delegate(await witnesses()),
          throwsA(isA<TombstonedDeviceException>()),
        );
        expect(await RealVeilStack.storedSovereignDocument(source), revoked);
        await Future.wait(responders).timeout(const Duration(seconds: 5));
      },
      skip: dylib == null,
    );
  }

  for (final scenario in ['hybrid', 'certificate', 'classic']) {
    for (final replies in [1, 3]) {
      test(
        'initial $scenario delegation with $replies signed time replies',
        () async {
          final root = await Directory.systemTemp.createTemp(
            'issue-with-time-',
          );
          addTearDown(() => root.delete(recursive: true));
          final servers = <ServerSocket>[];
          final responders = <Future<void>>[];
          addTearDown(
            () => Future.wait(servers.map((server) => server.close())),
          );
          final storage = FakeHvContainer().storage();
          expect(
            await storage.open(password: 'fixture', createIfMissing: true),
            isTrue,
          );
          addTearDown(storage.close);
          final lib = DynamicLibrary.open(dylib!);
          final phrase = veil.generateMasterPhrase();
          final nodeConfig = EmbeddedNode.configFromPhrase(
            phrase,
            difficulty: 4,
            lib: lib,
          );
          await storage.saveNodeConfig(nodeConfig);

          var secret = phrase;
          Uint8List? certificate;
          if (scenario == 'certificate') {
            secret = veil.generateSovereignRecoveryCode();
            certificate = veil.exportSovereignRecoveryCertificate(
              veil.createHybrid512SovereignBundle(phrase),
              phrase,
              secret,
            );
            await storage.storeFile(kSovereignBundleSetting, certificate);
          }
          final unavailable = await _servePublicationTime(
            servers,
            responders,
            agreeing: false,
          );
          Future<Map<String, Uint8List>?> provision(String configuration) =>
              RealVeilStack.ensureSovereignIdentity(
                storage,
                stagingBase: root.path,
                identityPhrase: secret,
                restoringIdentity: scenario != 'hybrid',
                publicationTimeConfig: configuration,
              );
          await expectLater(
            provision(unavailable),
            throwsA(isA<IdentityMaterialUnavailable>()),
          );
          expect(await readSovereignMaterial(storage), isNull);

          final offset = (scenario == 'certificate' ? -3650 : 3650) * 86400;
          final wall = DateTime.now().millisecondsSinceEpoch ~/ 1000;
          final available = await _servePublicationTime(
            servers,
            responders,
            agreeing: true,
            agreeingOffset: offset,
            replies: replies,
          );
          final files = (await provision(available))!;
          expect(files.containsKey('initial-mailbox-v1'), replies == 1);
          await Future.wait(responders).timeout(const Duration(seconds: 5));
          final credential = certificate;
          if (credential != null) {
            expect(
              EmbeddedNode.identityDocumentNodeId(
                files[kIdentityDocumentFile]!,
              ),
              credential.sublist(6, 38),
            );
          }
          final material = await Directory('${root.path}/material').create();
          await materialiseSovereignIdentity(material.path, files);
          expect(
            EmbeddedNode.delegationValidUntil(material.path, lib: lib),
            closeTo(wall + offset + 30 * 86400, 5),
          );
          expect(await readSovereignMaterial(storage), isNotNull);
          if (replies == 1) {
            // The single reply must not authorize any later device operation.
            await Future.wait(servers.map((server) => server.close()));
            servers.clear();
            final other = EmbeddedNode.configFromPhrase(
              veil.generateMasterPhrase(),
              difficulty: 4,
              lib: lib,
            );
            expect(
              await RealVeilStack.delegateDeviceIntoDocument(
                storage,
                stagingBase: root.path,
                secret: secret,
                devicePubkey: identityConfigFields(other)!.publicKey,
                publicationTimeConfig: available,
              ),
              DeviceDelegation.failed,
            );
            expect(
              await RealVeilStack.storedSovereignDocument(storage),
              files[kIdentityDocumentFile],
            );
          }
        },
        skip: dylib == null,
      );
    }
  }

  test(
    'embedded node restores its verified publication time after a restart',
    () async {
      final root = await Directory.systemTemp.createTemp('delegation-time-');
      addTearDown(() => root.delete(recursive: true));
      final servers = <ServerSocket>[];
      final responders = <Future<void>>[];
      addTearDown(() => Future.wait(servers.map((server) => server.close())));
      final container = FakeHvContainer();
      final storage = container.storage();
      expect(
        await storage.open(password: 'fixture', createIfMissing: true),
        isTrue,
      );
      addTearDown(storage.close);
      final lib = DynamicLibrary.open(dylib!);
      expect(lib.providesSymbol('veil_node_publication_time'), isTrue);
      final identity = EmbeddedNode.configFromPhrase(
        veil.generateMasterPhrase(),
        lib: lib,
      );
      final first = await Directory('${root.path}/a').create();
      final second = await Directory('${root.path}/b').create();
      final checkpoint = await PublicationTimeCheckpoint.restore(
        first.path,
        storage,
      );
      final publicationTime = await _servePublicationTime(
        servers,
        responders,
        agreeing: true,
      );

      Future<EmbeddedNode> start(Directory dir) async {
        final admin = '${dir.path}/admin.sock';
        final node = EmbeddedNode.startDeferred(admin, lib: lib);
        addTearDown(node.stop);
        final config = EmbeddedNode.composeConfig(
          identityToml: identity,
          listenTransport: 'quic://127.0.0.1:0',
          ipcSocket: '${dir.path}/ipc.sock',
          adminSocket: admin,
          useBundledSeeds: false,
          meetingPoints: const [],
          identityDir: dir.path,
          lib: lib,
        );
        expect(await node.publicationTime(), isNull);
        await node.applyConfigAsync(
          withPublicationTime(config, publicationTime),
        );
        return node;
      }

      final node = await start(first);
      await Future.wait(responders).timeout(const Duration(seconds: 5));
      final interval = await node.publicationTime();
      expect(interval, isNotNull);
      await node.startPublicationVerificationClock();
      final window = node.publicationVerificationTime;
      expect(window, isNotNull);
      expect(window!.earliestUnix, lessThanOrEqualTo(interval!.latestUnix));
      expect(window.latestUnix, greaterThanOrEqualTo(interval.latestUnix + 20));
      final wall = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      expect(interval.earliestUnix, greaterThan(wall + 20));
      expect(
        interval.latestUnix,
        inInclusiveRange(interval.earliestUnix, wall + 45),
      );
      // Simulate process death: no final checkpoint flush before reopening.
      await checkpoint.start();
      addTearDown(checkpoint.close);
      node.stop();
      await storage.close();
      await Future.wait(servers.map((server) => server.close()));
      servers.clear();

      final reopened = container.storage();
      expect(
        await reopened.open(password: 'fixture', createIfMissing: false),
        isTrue,
      );
      addTearDown(reopened.close);
      await PublicationTimeCheckpoint.restore(second.path, reopened);
      expect(await File('${second.path}/publication-time-v1').length(), 76);
      final restarted = await start(second);
      final after = await restarted.publicationTime();
      expect(after, isNotNull);
      expect(
        after!.earliestUnix,
        inInclusiveRange(interval.earliestUnix, interval.latestUnix + 5),
      );
    },
    skip: dylib == null ? 'set VEIL_FFI_DYLIB' : false,
    timeout: const Timeout(Duration(minutes: 5)),
  );

  for (final scenario in [
    'system calendar',
    'publication time',
    'unavailable publication time',
  ]) {
    _testRenewal(scenario, dylib, skip: skip);
  }
}

void _testRenewal(String scenario, String? dylib, {required bool skip}) {
  testWidgets(
    'trusted certificate renewal uses $scenario without a secret dialog',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      Directory? root;
      HiddenVolumeStorage? storage;
      RealVeilStack? stack;
      late int previousUntil;
      late String binding;
      late _FixtureVault vault;
      late NodeId owner;
      final servers = <ServerSocket>[];
      final responders = <Future<void>>[];
      String? publicationTime;
      final verifiedTime = scenario == 'publication time';
      final unavailableTime = scenario == 'unavailable publication time';
      var wall = DateTime.now();
      final guard = DelegationCalendarGuard(
        wall: () => wall,
        elapsed: () => Duration.zero,
      );

      try {
        await tester.runAsync(() async {
          root = await Directory.systemTemp.createTemp('trusted-renewal-');
          final profile = storage = HiddenVolumeStorage.async(
            workerSpaceOpener('${root!.path}/store.hv'),
          );
          expect(
            await profile.open(password: 'fixture', createIfMissing: true),
            isTrue,
          );
          final lib = DynamicLibrary.open(dylib!);
          final phrase = veil.generateMasterPhrase();
          final bundle = veil.createHybrid512SovereignBundle(phrase);
          final code = veil.generateSovereignRecoveryCode();
          final certificate = veil.exportSovereignRecoveryCertificate(
            bundle,
            phrase,
            code,
          );
          // A distinct, valid local signing key for this test device.
          await profile.saveNodeConfig(
            EmbeddedNode.configFromPhrase(
              veil.generateMasterPhrase(),
              lib: lib,
            ),
          );
          await profile.storeFile(kSovereignBundleSetting, certificate);
          final live = stack = await RealVeilStack.startDeniable(
            storage: profile,
            runtimeDirBase: '${root!.path}/runtime',
            lib: lib,
            identityPhrase: code,
            restoringIdentity: true,
            listenPort: await freePort(),
            debugMetricsPort: await freePort(),
            useBundledSeeds: false,
            meetingPoints: const [],
          );
          owner = live.myInvite.nodeId;
          expect(owner, NodeId(certificate.sublist(6, 38)));
          binding = live.trustedRenewalBinding!;
          previousUntil = live
              .ownDeviceDelegationHealth(lib: lib)
              .validUntilUnix!;
          vault = _FixtureVault();
          expect(
            verifiesTrustedRenewalSecret(
              secret: code,
              identity: owner,
              credential: certificate,
            ),
            isTrue,
          );
          expect(
            await TrustedDeviceRenewalStore(
              vault,
            ).enable(profile, binding, code, current: () => true),
            isTrue,
          );
          // Close the first node and the native HV worker. Reopen the same
          // profile using only its ordinary unlock password, not the code.
          await live.dispose();
          stack = null;
          await profile.close();
          storage = null;
          final reopened = storage = HiddenVolumeStorage.async(
            workerSpaceOpener('${root!.path}/store.hv'),
          );
          expect(
            await reopened.open(password: 'fixture', createIfMissing: false),
            isTrue,
          );
          final restarted = stack = await RealVeilStack.startDeniable(
            storage: reopened,
            runtimeDirBase: '${root!.path}/runtime',
            lib: lib,
            listenPort: await freePort(),
            debugMetricsPort: await freePort(),
            useBundledSeeds: false,
            meetingPoints: const [],
          );
          expect(restarted.myInvite.nodeId, owner);
          expect(restarted.trustedRenewalBinding, binding);
          expect(
            restarted.ownDeviceDelegationHealth(lib: lib).validUntilUnix,
            previousUntil,
          );
          // Native certificate lifetimes are stamped in whole seconds.
          await Future<void>.delayed(const Duration(seconds: 2));
          if (verifiedTime) {
            publicationTime = await _servePublicationTime(
              servers,
              responders,
              agreeing: true,
            );
            expect(guard.continuous, isTrue);
            wall = wall.add(const Duration(days: 3650));
            expect(guard.continuous, isFalse);
          } else if (unavailableTime) {
            publicationTime = await _servePublicationTime(
              servers,
              responders,
              agreeing: false,
            );
          }
        });
        final live = stack!;
        final profile = storage!;
        late BuildContext pageContext;
        late WidgetRef pageRef;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appControllerProvider.overrideWith(() => _FixtureApp(owner)),
              storageProvider.overrideWithValue(profile),
              realStackProvider.overrideWith((_) => live),
              groupServiceProvider.overrideWithValue(null),
              trustedRenewalVaultProvider.overrideWithValue(vault),
              delegationCalendarGuardProvider.overrideWithValue(guard),
              delegationPublicationTimeProvider.overrideWithValue(
                publicationTime,
              ),
            ],
            child: MaterialApp(
              localizationsDelegates: AppL10n.localizationsDelegates,
              supportedLocales: AppL10n.supportedLocales,
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) {
                    pageContext = context;
                    pageRef = ref;
                    return const Text('test identity');
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        // Use the production automatic path after rebuilding the store from
        // the persisted record, not a direct native renewal with the code.
        await tester.runAsync(() async {
          await offerDeviceDelegationRenewal(
            pageContext,
            pageRef,
            automaticOnly: true,
          ).timeout(const Duration(seconds: 30));
          await Future.wait(responders).timeout(const Duration(seconds: 5));
        });
        await tester.pumpAndSettle();
        final l = AppL10n.of(pageContext);
        expect(find.byType(SovereignSecretDialog), findsNothing);
        expect(
          find.text(l.trustedDeviceRenewed),
          unavailableTime ? findsNothing : findsOneWidget,
          reason:
              'Visible renewal result: '
              '${tester.widgetList<Text>(find.descendant(of: find.byType(SnackBar), matching: find.byType(Text))).map((widget) => widget.data).toList()}; '
              'identity trace: ${devLogSnapshot(limit: 150).lines.where((line) => line.contains("xVeil[identity]")).toList()}',
        );
        await tester.runAsync(() async {
          final after = live.ownDeviceDelegationHealth();
          expect(
            after.validUntilUnix,
            unavailableTime
                ? previousUntil
                : greaterThan(previousUntil + (verifiedTime ? 25 : 0)),
          );
          expect(live.myInvite.nodeId, owner);
          expect(live.trustedRenewalBinding, binding);
          final bytes = await RealVeilStack.sovereignReceiveAddress(profile);
          expect(NodeId(bytes!), owner);
        });
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(() async {
          for (final server in servers) {
            await server.close();
          }
          await stack?.dispose();
          await storage?.close();
          if (root != null) await root!.delete(recursive: true);
        });
      }
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
