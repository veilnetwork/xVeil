import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/state/device_sync_bridge.dart'
    show deviceSyncBridgeProvider;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/network_observation.dart';
import 'package:xveil/state/network_reconnect.dart';
import 'package:xveil/state/group_service_providers.dart'
    show groupServiceProvider;
import 'package:xveil/state/p2p_policy_controller.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/crypto/blake3.dart';
import 'package:xveil/data/node/embedded_node.dart' show EmbeddedNode;
import 'package:xveil/state/group_crypto.dart'
    show setIdentityDocumentLookup, debugClearVerdicts;
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/data/transport/veil_transport.dart'
    show NetworkAttachment;
import 'package:xveil/data/node/embedded_yggdrasil.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/hv_native.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/data/transport/veil_native.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/domain/p2p_policy.dart';

import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/state/group_service.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/ratchet_persistence.dart';
import 'package:xveil/data/node/ratchet_ffi.dart';
import 'package:xveil/data/transport/nostr_mail.dart';
import 'package:xveil/data/transport/nostr_device_code.dart';
import 'package:xveil/state/nostr_chat.dart';
import 'package:xveil/features/chat/chat_routes.dart';
import 'package:xveil/features/settings/device_routes.dart';
import 'package:xveil/state/p2p_endpoint_service.dart';
import 'package:xveil/state/yggdrasil_binding.dart';
import 'support/android_nostr.dart';
import 'support/device_cloud.dart';
import 'support/isolated_chat.dart';
import 'support/mesh_calls.dart';
import 'support/embedded_room.dart';
import 'support/embedded_handover.dart';
import 'support/stand_gate.dart';
import 'support/fake_setting_storage.dart';

final worker = Platform.environment['XV_YGG_WORKER_TEST'];
final veil = Platform.environment['VEIL_FFI_DYLIB'];

// Only the platform observation is synthetic. The app provider, IPC and
// both embedded workers use their normal network-change paths.
class _StandNetwork extends Fake implements NetworkObservationSource {
  final events = StreamController<NetworkObservation>.broadcast();

  @override
  Stream<NetworkObservation> get changes => events.stream;

  @override
  Future<NetworkObservation> current() async =>
      const NetworkObservation(NetworkAttachment.wifi, validated: true);
}

void main() {
  test(
    'failed embedded boot never publishes the host address or replaces a damaged seed',
    () async {
      final store = FakeSettingStorage();
      await store.putSetting(yggdrasilSetting, '1');
      Future<String?> system(bool present) =>
          EmbeddedYggdrasil.systemPermission(store, workerPresent: present);
      const embeddedBuild = String.fromEnvironment('XVEIL_YGG_UPLINK');
      expect(await system(false), embeddedBuild.isEmpty ? '1' : null);
      expect(await system(true), isNull);
      await store.putSetting('node.yggdrasil.seed.v1', 'damaged');
      expect(
        await EmbeddedYggdrasil.start(
          profile: store,
          anonymous: false,
          lanListen: true,
          executable: Platform.resolvedExecutable,
        ),
        isNull,
      );
      expect(await store.getSetting('node.yggdrasil.seed.v1'), 'damaged');
      expect(await system(false), isNull);
      await store.putSetting(yggdrasilSystemOnlySetting, '1');
      expect(await system(true), '1');
    },
  );
  test(
    'invalid worker handshake closes the child before boot returns',
    () async {
      final root = await Directory.systemTemp.createTemp('xv-worker-failure-');
      addTearDown(() => root.delete(recursive: true));
      final script = File('${root.path}/helper');
      await script.writeAsString(r'''#!/bin/sh
echo "$$" > "$0.pid"
echo INVALID
/bin/cat >/dev/null
''');
      expect(
        (await Process.run('/bin/chmod', ['700', script.path])).exitCode,
        0,
      );
      final store = FakeSettingStorage();
      await store.putSetting(yggdrasilSetting, '1');
      expect(
        await EmbeddedYggdrasil.start(
          profile: store,
          anonymous: false,
          lanListen: true,
          executable: script.path,
        ),
        isNull,
      );
      final pid = int.parse(
        (await File('${script.path}.pid').readAsString()).trim(),
      );
      expect(
        (await Process.run('/bin/ps', ['-p', '$pid', '-o', 'pid='])).exitCode,
        1,
      );
    },
    skip: !Platform.isMacOS && !Platform.isLinux,
  );

  test(
    'disabled, anonymous, system-only or denied P2P never provision keys',
    () async {
      final store = FakeSettingStorage();
      Future<EmbeddedYggdrasil?> start({
        bool anonymous = false,
        bool lanListen = true,
      }) => EmbeddedYggdrasil.start(
        profile: store,
        anonymous: anonymous,
        lanListen: lanListen,
        executable: Platform.resolvedExecutable,
      );
      expect(await start(), isNull);
      await store.putSetting(yggdrasilSetting, '1');
      expect(await start(anonymous: true), isNull);
      expect(await start(lanListen: false), isNull);
      await store.putSetting(kP2PGlobalPolicySettingKey, 'denied');
      expect(await start(), isNull);
      await store.putSetting(kP2PGlobalPolicySettingKey, 'broken');
      expect(await start(), isNull);
      store.settings.remove(kP2PGlobalPolicySettingKey);
      await store.putSetting(yggdrasilSystemOnlySetting, '1');
      expect(await start(), isNull);
      expect(
        store.settings.keys,
        unorderedEquals([yggdrasilSetting, yggdrasilSystemOnlySetting]),
      );
    },
  );

  test(
    'network return only wakes the configured uplink while policy allows it',
    () async {
      final root = await Directory.systemTemp.createTemp('xv-worker-retry-');
      addTearDown(() => root.delete(recursive: true));
      final script = File('${root.path}/helper');
      await script.writeAsString(r'''#!/bin/sh
/bin/dd bs=1 count=34 of=/dev/null 2>/dev/null
printf "XVEIL4 %064d 201::1\n" 1
for reply in REJECT RETRY; do
  /bin/dd bs=1 count=35 2>/dev/null >> "$0.commands"
  echo "$reply 0"
done
/bin/cat >> "$0.commands"
''');
      expect(
        (await Process.run('/bin/chmod', ['700', script.path])).exitCode,
        0,
      );
      final profile = FakeSettingStorage();
      await profile.putSetting(yggdrasilSetting, '1');
      final mesh = (await EmbeddedYggdrasil.start(
        profile: profile,
        anonymous: false,
        lanListen: true,
        executable: script.path,
      ))!;
      addTearDown(mesh.close);
      final network = StreamController<NetworkAttachment>.broadcast(sync: true);
      addTearDown(network.close);
      mesh.watchNetwork(network.stream);
      // A newer outage invalidates a queued wake. The next valid command
      // gets the response from an older worker that lacks this operation.
      network.add(NetworkAttachment.wifi);
      network.add(NetworkAttachment.offline);
      await mesh.recheck((_) async => true);
      for (final attachment in [
        NetworkAttachment.wifi,
        NetworkAttachment.cellular,
      ]) {
        network.add(attachment);
        await mesh.recheck((_) async => true);
        expect(mesh.running, isTrue);
      }
      await profile.putSetting(yggdrasilSystemOnlySetting, '1');
      network.add(NetworkAttachment.ethernet);
      await mesh.recheck((_) async => true);
      expect(mesh.running, isFalse);
      expect(network.hasListener, isFalse);
      final wake = Uint8List(35)..[32] = 4;
      expect(await File('${script.path}.commands').readAsBytes(), [
        ...wake,
        ...wake,
      ]);
    },
    skip: !EmbeddedYggdrasil.configured || !Platform.isMacOS,
  );

  final auto = Platform.environment['XV_YGG_AUTO'] == '1';
  final linked = Platform.environment['XV_NG_DEVICES'] == 'linked';
  final devices = linked || Platform.environment['XV_NG_DEVICES'] == '1';
  final handover = Platform.environment['XV_NG_HANDOVER'] == '1';
  final coldFile = Platform.environment['XV_NG_FILE'] == '1';
  final triangle = Platform.environment['XV_NG_ROOM'];
  test(
    triangle != null
        ? 'three independent embedded profiles in a video room'
        : devices
        ? "linked devices restore cloud sync over signed embedded routes"
        : handover
        ? 'groups and channels move from embedded Yggdrasil to Nostr and Veil'
        : coldFile
        ? 'a group download connects two embedded workers before the next poll'
        : auto
        ? 'signed Nostr offers connect isolated workers after restart'
        : 'three profile workers retain concurrent sessions across peer loss and restore addresses on unlock',
    () async {
      expect(ensureVeilClientLoaded(dylibPath: veil!), isTrue);
      expect(ensureHiddenVolumeLoaded(), isTrue);
      final host = Platform.environment['XV_YGG_BUNDLE_HOST'];
      if (host != null) {
        expect(
          Platform.isWindows
              ? EmbeddedYggdrasil.windowsWorkerInBundle(host)
              : EmbeddedYggdrasil.workerInBundle(host),
          worker,
        );
      }
      final lib = DynamicLibrary.open(veil!);
      final root = await standProfileRoot();
      if (runtimeCleanupAllowed(root.path)) {
        addTearDown(() => root.delete(recursive: true));
      }
      final stores = <int, HiddenVolumeStorage>{};
      final stacks = <int, RealVeilStack>{};
      final stand = IsolatedChatStand(lib, const []);
      final chats = <int, MessagingService>{};
      final groups = <int, GroupService>{};
      Future<void> stopChat(int i) async {
        final chat = chats.remove(i);
        final group = groups.remove(i);
        if (chat == null) return;
        try {
          if (group != null && !group.isDisposed) {
            await stand.closeGroups(chat, group);
          }
        } finally {
          await chat.dispose();
        }
      }

      Future<void> stop(int index) async {
        await stopChat(index);
        final stack = stacks.remove(index);
        final mesh = stack?.embeddedYggdrasil;
        try {
          await stack?.dispose();
        } finally {
          await stores.remove(index)?.close();
        }
        if (mesh != null) {
          expect(mesh.running, isFalse);
          if (Platform.isWindows) {
            final status = await Process.run('powershell.exe', [
              '-NoProfile',
              '-NonInteractive',
              '-Command',
              r"$ErrorActionPreference = 'Stop'; "
                  'if (Get-Process | Where-Object { \$_.Id -eq ${mesh.pid} }) '
                  '{ exit 1 }; exit 0',
            ]);
            expect(
              status.exitCode,
              0,
              reason: 'worker ${mesh.pid} still alive',
            );
            return;
          }
          final status = await Process.run('/bin/ps', [
            '-p',
            '${mesh.pid}',
            '-o',
            'pid=',
          ]);
          expect(status.exitCode, 1);
          expect(status.stdout, isEmpty);
        }
      }

      Uint8List? adoptedOnSibling;
      if (linked) {
        // Registered before the stop callbacks so no running service can
        // repair a lost write or satisfy this check from a memory cache.
        addTearDown(() async {
          final expected = adoptedOnSibling;
          if (expected == null) return;
          expect(stacks, isEmpty);
          expect(stores, isEmpty);
          final storage = HiddenVolumeStorage.async(
            workerSpaceOpener('${root.path}/1.hv'),
          );
          try {
            expect(
              await storage.open(
                password: 'mesh-profile-fixture',
                createIfMissing: false,
              ),
              isTrue,
            );
            final saved = await RealVeilStack.storedSovereignDocument(
              storage,
              strict: true,
            );
            expect(listEquals(saved, expected), isTrue);
            stdout.writeln('Embedded stand passed offline document reopen');
          } finally {
            await storage.close();
          }
        });
      }
      addTearDown(() => stop(0));
      addTearDown(() => stop(1));
      addTearDown(() => stop(2));
      final gates = <int, StandGate>{};
      Future<RealVeilStack> boot(int i, {bool fresh = true}) async {
        final storage = stores[i] = HiddenVolumeStorage.async(
          workerSpaceOpener('${root.path}/$i.hv'),
        );
        expect(
          await storage.open(
            password: 'mesh-profile-fixture',
            createIfMissing: fresh,
          ),
          isTrue,
        );
        if (fresh) {
          await storage.saveNodeConfig(
            await File(
              'test/native/fixtures/ratchet_state_identity_$i.toml',
            ).readAsString(),
          );
          await storage.putSetting(yggdrasilSetting, '1');
        }
        final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
        final port = socket.port;
        socket.close();
        final stack = stacks[i] = await RealVeilStack.startDeniable(
          storage: storage,
          runtimeDirBase: '${root.path}/rt$i',
          lib: lib,
          listenPort: port,
          lanListen: true,
          debugMetricsPort: 0,
          useBundledSeeds: false,
          meetingPoints: const [],
          yggdrasilWorkerForTest: worker,
          meshInboundPortForTest: handover
              ? (port) async => (gates[i] = await StandGate.open(port)).port
              : null,
        );
        expect(stack.embeddedYggdrasil?.running, isTrue);
        expect(stack.yggdrasilListener!.config, contains('tcp://[::1]:'));
        expect(
          stack.yggdrasilListener!.config,
          isNot(contains(stack.yggdrasilListener!.transport)),
        );
        return stack;
      }

      if (triangle != null) {
        final index = 'ABC'.indexOf(Platform.environment['XV_YGG_ROLE']!);
        await exerciseEmbeddedRoom(
          stand: stand,
          directory: triangle,
          index: index,
          boot: (fresh) async =>
              (await boot(index, fresh: fresh), stores[index]!),
          stop: () => stop(index),
        );
        return;
      }

      final a = await boot(0);
      final b = await boot(1);
      final left = a.embeddedYggdrasil!;
      final right = b.embeddedYggdrasil!;
      expect(left.pid, isNot(right.pid));
      expect(left.publicKey, isNot(right.publicKey));
      expect(
        Uri.parse(left.listener.transport).host,
        isNot(Uri.parse(right.listener.transport).host),
      );
      final caller = a.transport as VeilFlutterTransport;
      final callee = b.transport as VeilFlutterTransport;
      final remote = BootstrapInvite.parse(await callee.createInvite());
      final local = BootstrapInvite.parse(await caller.createInvite());
      final target = right.listener.invitationFor(remote, remote)!.toUri();
      await expectLater(caller.joinP2PEndpoint(target), throwsStateError);
      if (auto) {
        final relay = await AndroidNostrStand.start(
          InternetAddress.loopbackIPv4,
          loopbackPort: int.parse(
            Platform.environment['XVEIL_NOSTR_STAND_PORT']!,
          ),
        );
        relay.online = true;
        final events = NostrMailEvents.load(library: lib)!;
        final ids = [local.nodeId, remote.nodeId];
        final settings = (
          code: NostrChatCode.create(ids.first, ids.last),
          urls: relay.localUrl.toString(),
          alongsideRelays: false,
          groups: true,
          endpoints: true,
        );
        final allowed = [false, true];
        var denyFirstPull = false;
        VeilFlutterTransport client(int i) =>
            stacks[i]!.transport as VeilFlutterTransport;
        Future<void> wait(String stage, Future<bool> Function() ready) async {
          final watch = Stopwatch()..start();
          while (!await ready()) {
            if (watch.elapsed.inSeconds > 35) fail(stage);
            await Future<void>.delayed(const Duration(milliseconds: 200));
          }
          stdout.writeln('Embedded stand passed $stage');
        }

        Future<bool> direct() async =>
            (await client(0).peerPnetStatus(ids[1].bytes)).admitted &&
            (await client(1).peerPnetStatus(ids[0].bytes)).admitted;
        NodeId? master;
        Future<NostrChats> start(int i) async {
          final store = stores[i]!;
          final peer = ids[1 - i];
          if (!linked || master == null) {
            await store.upsertContact(
              Contact(nodeId: peer, status: ContactStatus.accepted),
            );
          } else {
            expect(await store.getContact(peer), isNull);
          }
          final service = chats[i] =
              MessagingService(
                  client(i),
                  store,
                  anonymous: false,
                  p2pStreamAllowed: (p) async =>
                      !devices &&
                      allowed[i] &&
                      !(denyFirstPull && i == 0) &&
                      p == peer,
                )
                ..ratchet = ratchetPersistenceFor(stacks[i], store)
                ..start();
          final mail = NostrChats(
            stacks[i]!.myInvite.nodeId,
            store,
            client(i),
            service,
            events,
            stacks[i]!.ratchetState as FfiRatchetStateHandle,
            endpointPolicy: (p) async => allowed[i] && p == peer,
            deviceConnectivity: stacks[i]!.embeddedYggdrasil?.connectivity,
            deviceDiscovery: () => canDiscoverDevices(
              store,
              stacks[i]!.yggdrasilListener,
              embedded: true,
            ),
          );
          addTearDown(mail.close);
          return mail;
        }

        Future<GroupService> openGroup(int i) async => groups[i] = await stand
            .groups(i, master ?? ids[i], client(i), stores[i]!, chats[i]!);
        late String phrase;
        // Only the initial contact checkpoint uses a local bootstrap.
        await caller.joinP2PEndpoint(
          BootstrapInvite(
            publicKey: remote.publicKey,
            nonce: remote.nonce,
            algo: remote.algo,
            transport: 'quic://127.0.0.1:${b.listenPort}',
          ).toUri(),
        );
        await wait('checkpoint session', direct);
        for (final i in [0, 1]) {
          final mail = await start(i);
          if (!linked) {
            expect(await mail.save(ids[1 - i], settings), isTrue);
            expect(mail.hasCheckpoint(ids[1 - i]), isTrue);
          }
          mail.close();
        }
        if (devices) {
          phrase = await linkStandDevices(
            await openGroup(0),
            await openGroup(1),
            stores[0]!,
            wait,
          );
          await RealVeilStack.ensureSovereignIdentity(
            stores[0]!,
            stagingBase: root.path,
            identityPhrase: phrase,
            lib: lib,
          );
          expect(
            await RealVeilStack.delegateDeviceIntoDocument(
              stores[0]!,
              secret: phrase,
              devicePubkey: remote.publicKey,
              stagingBase: root.path,
              lib: lib,
            ),
            DeviceDelegation.delegated,
          );
          final doc = (await RealVeilStack.storedSovereignDocument(
            stores[0]!,
          ))!;
          expect(
            await RealVeilStack.adoptSovereignDocument(
              stores[1]!,
              document: doc,
              stagingBase: root.path,
              lib: lib,
            ),
            SovereignDocumentAdoption.adopted,
          );
          master = NodeId(EmbeddedNode.identityDocumentNodeId(doc, lib: lib));
          setIdentityDocumentLookup((id) => id == master ? doc : null);
          addTearDown(() {
            setIdentityDocumentLookup(null);
            debugClearVerdicts();
          });
        }
        await stop(0);
        await stop(1);
        Future<GroupService> restoreGroup(
          int i,
          RealVeilStack stack,
          NodeId other,
        ) async {
          final group = await openGroup(i);

          group.myDeviceReader = client(i).nodeId;
          expect(await group.resolveMyDevice(), ids[i]);
          chats[i]!.selfIdentityHex = () async => group.selfId.hex;
          // A linked sender authenticates as our shared identity. This
          // address is not a contact, even with a paired Nostr route.
          chats[i]!.onGroupEntryFromStranger = (peer, json) =>
              group.receiveGroupFrame(peer, json, fromStranger: true);
          chats[i]!.allowStrangerGroupSync = group.allowStrangerGroupSync;
          chats[i]!.allowStrangerGroupReassembly =
              group.allowStrangerGroupReassembly;
          chats[i]!.sovereignAuthority = group.sovereignAuthority;
          chats[i]!.isOwnDevice = group.isMyDeviceOrMaster;
          chats[i]!.myOtherDevices = group.addressableOwnDevices;
          expect(stack.myInvite.nodeId, master);
          expect(await group.isMyDeviceOrMaster(other), isTrue);
          final targets = await group.addressableOwnDevices();
          expect(targets, contains(other));
          if (i == 0) {
            expect(
              targets.length,
              1,
              reason: 'creator must only address the sibling',
            );
          }
          return group;
        }

        if (linked) {
          final mail = <NostrChats>[];
          for (final i in [0, 1]) {
            final stack = await boot(i, fresh: false);
            await stores[i]!.removeConversation(ids[1 - i]);
            mail.add(await start(i));
            await restoreGroup(i, stack, ids[1 - i]);
          }
          expect(await direct(), isFalse);
          final code = NostrDeviceCode.create(master!, ids.first, ids.last);
          for (final i in [0, 1]) {
            final peer = ids[1 - i];
            final config = (
              code: code,
              urls: settings.urls,
              alongsideRelays: false,
              groups: false,
              endpoints: true,
            );
            expect(await mail[i].save(peer, config), isFalse);
            expect(await mail[i].saveDevice(peer, config), isTrue);
            expect(await mail[i].save(peer, settings), isFalse);
            expect(mail[i].hasCheckpoint(peer), isFalse);
            mail[i].close();
          }
          await stop(0);
          await stop(1);
        }
        final pause = File(Platform.environment['XV_YGG_DISCONNECT']!);
        await pause.create();
        final services = <P2PEndpointService>[];
        final restoredMail = <NostrChats>[];
        Future<void> checkDeviceRoute(
          int i,
          DirectLink link,
          DeviceDiscoveryStatus discovery,
        ) async {
          final snapshot = await DeviceRoutes.read(
            ids[1 - i],
            client(i),
            restoredMail[i],
          );
          expect(snapshot.direct, link);
          expect(snapshot.relay, isNot(RelayLink.connected));
          expect(snapshot.discovery, discovery);
        }

        final network = _StandNetwork();
        addTearDown(network.events.close);
        ProviderContainer? secondary;
        for (final i in [0, 1]) {
          final stack = await boot(i, fresh: false);
          if (i == 1 && !devices && !handover && !coldFile) {
            final container = ProviderContainer(
              overrides: [
                realStackProvider.overrideWith((_) => stack),
                sessionProvider.overrideWith((_) => null),
                networkObservationSourceProvider.overrideWithValue(network),
              ],
            );
            addTearDown(container.dispose);
            container.read(networkReconnectProvider);
            await wait(
              'initial Wi-Fi observation dispatched',
              () async => client(i).networkChangeGeneration >= 2,
            );
          }
          var mail = await start(i);
          final invite = BootstrapInvite.parse(await client(i).createInvite());
          expect(invite.nodeId, ids[i]);
          final other = ids[1 - i];
          final group = devices ? await restoreGroup(i, stack, other) : null;
          // Keep the first device's deterministic consent gate, but boot
          // the second with the app's live Nostr and P2P policy providers.
          P2PPolicyController? policy;
          if (linked && i == 1) {
            SharedPreferences.setMockInitialValues({});
            mail.close();
            final container = secondary = ProviderContainer(
              overrides: [
                storageProvider.overrideWithValue(stores[i]!),
                deniableBootProvider.overrideWithValue(
                  DeniableBootConfig(runtimeDir: '${root.path}/rt$i'),
                ),
                realStackProvider.overrideWith((_) => stack),
                messagingServiceProvider.overrideWithValue(chats[i]!),
                groupServiceProvider.overrideWithValue(group),
                prefsProvider.overrideWith(
                  (_) => SharedPreferences.getInstance(),
                ),
                veilTransportProvider.overrideWithValue(client(i)),
              ],
            );
            addTearDown(container.dispose);
            policy = container.read(p2pPolicyProvider.notifier);
            mail = container.read(nostrChatsProvider)!;
          }
          restoredMail.add(mail);
          expect(await mail.ready, isTrue);
          if (linked) {
            expect(mail.hasCheckpoint(other), isFalse);
            expect(mail.isDeviceRoute(other), isTrue);
          }
          final endpoints = P2PEndpointService(
            chats[i]!,
            localAllowsP2P:
                policy?.allowsPeer ?? (p) async => allowed[i] && p == other,
            messagingAllowsP2P:
                policy?.allowsMessagingPeer ??
                (p) async => allowed[i] && p == other,
            yggdrasilListener: stack.yggdrasilListener,
            embeddedYggdrasil: stack.embeddedYggdrasil,
            yggdrasilBinding: () async => YggdrasilBinding(
              NativeGroupSigner(
                identityToml: (await stores[i]!.loadNodeConfig())!,
                selfId: master ?? ids[i],
                selfPubKey: invite.publicKey,
                lib: lib,
              ),
            ),
            myIdentity: () => stack.myInvite,
            myTransportIdentity: () async => invite,
            selfNode: client(i).nodeId,
            listenScheme: () => stack.listenScheme,
            listenPort: () => stack.listenPort,
            lanListenEnabled: () => true,
            localAddresses: () async => [],
            acceptedPeers: () async => devices ? [] : [other],
            ownDevices: group?.addressableOwnDevices,
            isOwnDevice: group?.isMyDeviceOrMaster,
            pnetStatus: client(i).peerPnetStatus,
            joinEndpoint: client(i).joinP2PEndpoint,
          )..start();
          addTearDown(endpoints.dispose);
          services.add(endpoints);
          endpoints.onDirectSessionUp = chats[i]!.onDirectSessionUp;
          chats[i]!.routeFor = endpoints.routeFor;
        }
        bool advertised(int index) =>
            stacks[index]!.yggdrasilListener!.canAdvertise;
        expect(advertised(0) || advertised(1), isFalse);
        final before = relay.upgrades;
        if (devices) {
          await checkDeviceRoute(
            1,
            DirectLink.absent,
            DeviceDiscoveryStatus.meshUnavailable,
          );
        }
        await services[1].announceLocalEndpoints();
        if (devices) {
          await chats[1]!.nostrRouteFor!(ids[0])!.drain(
            (_) async => fail('unexpected chat'),
          );
          expect(
            relay.upgrades,
            before,
            reason: 'offline device must not query Nostr',
          );
        }
        expect(relay.accepted, isEmpty);
        final previousReads = relay.endpointReads;
        await pause.delete();
        await wait(
          'both neighbours connected',
          () async => advertised(0) && advertised(1),
        );
        expect(await direct(), isFalse);
        Future<void> poll(int i) => chats[i]!.nostrRouteFor!(ids[1 - i])!.drain(
          (msg) => chats[i]!.deliverInbound(msg, waitForReceipts: false),
        );
        await wait(
          'automatic encrypted announcement after offline boot',
          () async => relay.accepted.isNotEmpty,
        );
        if (linked) {
          final watch = Stopwatch()..start();
          while (relay.endpointReads == previousReads &&
              watch.elapsed < const Duration(seconds: 5)) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
          expect(
            relay.endpointReads,
            greaterThan(previousReads),
            reason: 'restored uplink must wake linked device discovery',
          );
        }
        final connected = relay.upgrades;
        if (devices) {
          await checkDeviceRoute(
            0,
            DirectLink.absent,
            DeviceDiscoveryStatus.denied,
          );
        }
        await poll(0);
        if (devices) {
          expect(
            relay.upgrades,
            connected,
            reason: 'denied device must not query Nostr',
          );
        }
        expect(services[0].knownEndpoints(ids[1]), isEmpty);
        expect(await direct(), isFalse);
        if (coldFile) {
          final owner = await openGroup(0);
          final member = await openGroup(1);
          final gid = await owner.createGroup('Embedded file after restart');
          Future<void> groupWait(String stage, Future<bool> Function() ready) =>
              wait(stage, () async {
                await poll(1);
                await poll(0);
                return ready();
              });
          expect(
            await owner.addControlOp(
              gid,
              ControlOp.addMember,
              target: ids[1],
              role: GroupRole.member,
            ),
            isTrue,
          );
          await groupWait(
            'Nostr membership',
            () async => await member.load(gid) != null,
          );
          final (cid, bytes) = await postStandAttachment(
            gid,
            chats[1]!,
            member,
            owner,
            groupWait,
          );
          expect(services[1].knownEndpoints(ids[0]), isEmpty);
          final replies = relay.liveReplies;
          relay.endpointReadsOnly = true;
          await fetchColdAttachment(
            gid: gid,
            groupCid: cid,
            groupData: bytes,
            owner: owner,
            holderId: ids[1],
            store: stores[0]!,
            addresses: () => services[0].knownEndpoints(ids[1]),
            permit: () => allowed[0] = true,
            direct: direct,
            verifyRoute: (addresses) {
              expect(relay.liveReplies, greaterThan(replies));
              for (final i in [0, 1]) {
                final saved = services[i].knownEndpoints(ids[1 - i]).single;
                expect(
                  BootstrapInvite.parse(saved).transport,
                  stacks[1 - i]!.yggdrasilListener!.transport,
                );
              }
            },
            disconnectRelay: () => relay.online = false,
            waitFor: wait,
          );
          for (final i in [0, 1]) {
            expect(stacks[i]!.embeddedYggdrasil!.running, isTrue);
            final peer = (await client(
              i,
            ).mailboxPeers()).where((p) => p.isActive).single;
            expect(peer.transport, stacks[1 - i]!.yggdrasilListener!.transport);
            expect(peer.relayCapable, isNot(true));
          }
          return;
        }
        allowed[0] = true;
        if (linked) {
          restoredMail[0].refreshEndpointPolicy();
          await wait(
            'linked offer after local permission without manual poll',
            () async => services[0].knownEndpoints(ids[1]).isNotEmpty,
          ).timeout(const Duration(seconds: 5));
        }
        await services[0].announceLocalEndpoints();
        await services[1].maybeShare(ids[0], force: true);
        await wait('mutual admission', () async {
          for (final i in [0, 1]) {
            await poll(i);
          }
          return direct();
        });
        for (final i in [0, 1]) {
          final peer = (await client(
            i,
          ).mailboxPeers()).where((p) => p.isActive).single;
          expect(peer.transport, stacks[1 - i]!.yggdrasilListener!.transport);
          expect(peer.relayCapable, isNot(true));
        }
        relay.online = false;
        Future<void> disconnect(String stage) async {
          await pause.create();
          await wait(
            stage,
            () async =>
                !advertised(0) &&
                !advertised(1) &&
                !(await client(0).mailboxPeers()).any((p) => p.isActive) &&
                !(await client(1).mailboxPeers()).any((p) => p.isActive),
          );
        }

        if (handover) {
          await exerciseEmbeddedHandover(
            denyFirstPull: (value) => denyFirstPull = value,
            stand: stand,
            groups: [await openGroup(0), await openGroup(1)],
            clients: [client(0), client(1)],
            stores: [stores[0]!, stores[1]!],
            chats: [chats[0]!, chats[1]!],
            nostr: relay,
            mail: restoredMail,
            disconnect: disconnect,
            restoreMesh: () async {
              await pause.delete();
              await wait(
                'both neighbours after relay loss',
                () async => advertised(0) && advertised(1),
              );
            },
            meshUp: () => advertised(0) || advertised(1),
            bothUp: () => advertised(0) && advertised(1),
            inbound: [gates[0]!, gates[1]!],
            probe: Platform.environment['XV_NG_TRACE'] == '1'
                ? (i) => stacks[i]!.embeddedYggdrasil!.probeForTest()
                : null,
            verifyOffline: (verify) async {
              for (final service in services) {
                service.dispose();
              }
              for (final mail in restoredMail) {
                mail.close();
              }
              await stop(0);
              await stop(1);
              for (final i in [0, 1]) {
                final storage = HiddenVolumeStorage.async(
                  workerSpaceOpener('${root.path}/$i.hv'),
                );
                try {
                  expect(
                    await storage.open(
                      password: 'mesh-profile-fixture',
                      createIfMissing: false,
                    ),
                    isTrue,
                  );
                  final group = GroupService(
                    storage,
                    NativeGroupSigner(
                      identityToml: (await storage.loadNodeConfig())!,
                      selfId: ids[i],
                      selfPubKey: [local, remote][i].publicKey,
                      lib: lib,
                    ),
                  );
                  try {
                    await verify(group, storage);
                  } finally {
                    await group.dispose();
                  }
                } finally {
                  await storage.close();
                }
              }
            },
          );
          return;
        }

        if (devices) {
          for (final i in [0, 1]) {
            await checkDeviceRoute(
              i,
              DirectLink.yggdrasil,
              DeviceDiscoveryStatus.suspended,
            );
          }
          final saved = services[0].knownEndpoints(ids[1]).single;
          expect(
            BootstrapInvite.parse(saved).transport,
            stacks[1]!.yggdrasilListener!.transport,
          );
          late Uint8List updatedDocument;
          late Uint8List extraKey;
          final originalRecipients = <List<NodeId>>[];
          bool authorizes(Uint8List doc, Uint8List key) =>
              EmbeddedNode.identityDocumentAuthorizes(
                document: doc,
                nodeId: master!.bytes,
                publicKey: key,
                lib: lib,
              );

          Future<void> announceDocument() async {
            updatedDocument = (await RealVeilStack.storedSovereignDocument(
              stores[0]!,
            ))!;
            expect(
              await groups[0]!.announceCurrentIdentityDocument(
                stacks[0]!,
                isCurrent: () => !groups[0]!.isDisposed,
              ),
              isTrue,
            );
          }

          Future<void> verifyDocument({required bool revoked}) async {
            Future<bool> announced(int receiver, Uint8List doc) async {
              final encoded = base64Encode(doc);
              return (await groups[receiver]!.deviceDocumentAnnouncements())
                  .any(
                    (event) =>
                        event.key == ids[1 - receiver].hex &&
                        event.payload['d'] == encoded,
                  );
            }

            final change = revoked ? 'revocation' : 'delegation';
            final unlinked = NodeId(blake3Hash(extraKey));
            await wait(
              '$change in sibling journal',
              () => announced(1, updatedDocument),
            );
            // Native adoption can re-sign the merged document. Match
            // exact wire bytes on each leg and verify all delegations
            // against the same identity across the merge.
            late Uint8List adopted;
            await wait('$change adopted', () async {
              adopted = (await RealVeilStack.storedSovereignDocument(
                stores[1]!,
              ))!;
              return authorizes(adopted, extraKey) == !revoked &&
                  EmbeddedNode.identityDocumentDeviceRevoked(
                        document: adopted,
                        nodeId: master!.bytes,
                        deviceId: unlinked.bytes,
                        localDocument: true,
                        lib: lib,
                      ) ==
                      revoked;
            });
            for (final key in [local.publicKey, remote.publicKey]) {
              expect(authorizes(adopted, key), isTrue);
            }
            await wait('$change echoed', () => announced(0, adopted));
            if (revoked) adoptedOnSibling = adopted;
            for (final i in [0, 1]) {
              expect(await groups[i]!.isMyDeviceOrMaster(unlinked), isFalse);
              expect(
                await groups[i]!.addressableOwnDevices(),
                unorderedEquals(originalRecipients[i]),
              );
            }
          }

          if (secondary != null) {
            // This stand linked both physical IDs before provisioning the
            // shared document. With no named owner device the identity is
            // also a fallback address. Record it before the extra delegation.
            for (final i in [0, 1]) {
              final recipients = await groups[i]!.addressableOwnDevices();
              expect(recipients, contains(ids[1 - i]));
              expect(
                recipients.every((id) => id == ids[1 - i] || id == master),
                isTrue,
              );
              originalRecipients.add(recipients);
            }
            secondary.read(deviceSyncBridgeProvider);
            await wait(
              'initial sibling document',
              () async => (await groups[0]!.deviceDocumentAnnouncements()).any(
                (event) => event.key == ids[1].hex,
              ),
            );
          }
          await exerciseDeviceCloud(
            primary: groups[0]!,
            secondary: groups[1]!,
            sender: chats[0]!,
            recipient: chats[1]!,
            source: stores[0]!,
            target: stores[1]!,
            phrase: phrase,
            wait: wait,
            retireKey: () async {
              if (secondary != null) {
                expect(
                  await RealVeilStack.revokeDeviceFromDocument(
                    stores[0]!,
                    secret: phrase,
                    deviceId: blake3Hash(extraKey),
                    stagingBase: root.path,
                    lib: lib,
                  ),
                  DocumentRevocation.tombstoned,
                );
                await announceDocument();
                expect(authorizes(updatedDocument, extraKey), isFalse);
                await verifyDocument(revoked: true);
                expect(relay.online, isFalse);
              }
              final result = await RealVeilStack.revokeDeviceFromDocument(
                stores[0]!,
                secret: phrase,
                deviceId: ids[1].bytes,
                stagingBase: root.path,
                lib: lib,
              );
              expect(result, DocumentRevocation.tombstoned);
              final latest = (await RealVeilStack.storedSovereignDocument(
                stores[0]!,
              ))!;
              setIdentityDocumentLookup((id) => id == master ? latest : null);
            },
            disconnect: () async {
              await disconnect('device link lost');
              if (secondary != null) {
                // Add a test-only device key while both transports are down.
                // Keep the receiver's verifier on the previous document.
                final fixture = await File(
                  'test/native/fixtures/ratchet_state_identity_2.toml',
                ).readAsString();
                extraKey = EmbeddedNode.signMessage(
                  fixture,
                  Uint8List.fromList([1]),
                  lib: lib,
                ).publicKey;
                expect(
                  await RealVeilStack.delegateDeviceIntoDocument(
                    stores[0]!,
                    secret: phrase,
                    devicePubkey: extraKey,
                    stagingBase: root.path,
                    lib: lib,
                  ),
                  DeviceDelegation.delegated,
                );
                await announceDocument();
                expect(authorizes(updatedDocument, extraKey), isTrue);
                expect(
                  authorizes(
                    (await RealVeilStack.storedSovereignDocument(stores[1]!))!,
                    extraKey,
                  ),
                  isFalse,
                );
              }
              await checkDeviceRoute(
                0,
                DirectLink.absent,
                DeviceDiscoveryStatus.meshUnavailable,
              );
            },
            reconnect: () async {
              await pause.delete();
              await wait('device link restored', direct);
              if (secondary != null) {
                await verifyDocument(revoked: false);
                expect(relay.online, isFalse);
              }
              await checkDeviceRoute(
                0,
                DirectLink.yggdrasil,
                DeviceDiscoveryStatus.suspended,
              );
            },
          );
          await wait(
            'revoked device disconnected',
            () async =>
                !(await client(0).mailboxPeers()).any((p) => p.isActive),
          );
          expect(stacks[0]!.embeddedYggdrasil!.running, isTrue);
          expect(services[0].knownEndpoints(ids[1]), isEmpty);
          expect(await chats[0]!.nostrRouteFor!(ids[1])!.accepted(), isFalse);
          await checkDeviceRoute(
            0,
            DirectLink.absent,
            DeviceDiscoveryStatus.unverified,
          );
          await expectLater(client(0).joinP2PEndpoint(saved), throwsStateError);
          expect(await direct(), isFalse);
          expect(relay.online, isFalse);
          if (secondary != null) {
            expect(adoptedOnSibling, isNotNull);
            final policy = secondary.read(p2pPolicyProvider.notifier);
            expect(await policy.set(P2PGlobalPolicy.denied), isTrue);
            expect(stacks[1]!.embeddedYggdrasil!.running, isFalse);
            expect(policy.allowsOwnDeviceEndpoints, isFalse);
            final stopped = relay.upgrades;
            await poll(1);
            expect(relay.upgrades, stopped);
            stdout.writeln(
              'Embedded stand passed profile denial without relay lookup',
            );
          }
          return;
        }
        const body = 'signed mesh after restart';
        await chats[0]!.sendText(ids[1], body);
        await wait('delivery without Nostr', () async {
          final sent = (await stores[0]!.loadMessages(
            ids[1].hex,
          )).where((m) => m.body == body).single;
          if (sent.status != MessageStatus.delivered) return false;
          final got = (await stores[1]!.loadMessages(
            ids[0].hex,
          )).where((m) => m.body == body).single;
          expect(got.id, sent.id);
          return true;
        });
        Future<void> changeNetwork(NetworkAttachment kind) async {
          final receipt = client(1).networkAttachments.first;
          network.events.add(
            NetworkObservation(
              kind,
              metered: kind == NetworkAttachment.cellular,
              validated: kind != NetworkAttachment.offline,
            ),
          );
          expect(await receipt.timeout(const Duration(seconds: 25)), kind);
          stdout.writeln('Embedded stand observed sender network ${kind.name}');
        }

        await disconnect('lost both links');
        await changeNetwork(NetworkAttachment.offline);
        const queued = 'while the mesh is offline';
        for (final i in [0, 1]) {
          expect(stacks[i]!.embeddedYggdrasil!.running, isTrue);
          await chats[i]!.sendText(ids[1 - i], queued);
          final record = (await stores[i]!.loadMessages(
            ids[1 - i].hex,
          )).where((m) => m.body == queued).single;
          expect(record.status, isNot(MessageStatus.delivered));
        }
        final file = Uint8List(2 * 1024 * 1024 + 17);
        for (var n = 0; n < file.length; n++) {
          file[n] = (n ^ (n >> 7) ^ (n >> 14)) & 255;
        }
        const fileName = 'queued-mesh.bin';
        await chats[1]!.sendFile(ids[0], file, fileName);
        Future<Message> sentFile() async => (await stores[1]!.loadMessages(
          ids[0].hex,
        )).where((m) => m.fileName == fileName).single;
        final queuedFile = await sentFile();
        expect(queuedFile.status, isNot(MessageStatus.delivered));
        expect(
          (await stores[0]!.loadMessages(
            ids[1].hex,
          )).where((m) => m.fileName == fileName),
          isEmpty,
        );
        await changeNetwork(NetworkAttachment.cellular);
        await pause.delete();
        await wait(
          'routing neighbour returned',
          () async => advertised(0) && advertised(1),
        );
        await wait('reconnected without Nostr', direct);
        await wait('both queues delivered once', () async {
          for (final i in [0, 1]) {
            final messages = (await stores[i]!.loadMessages(
              ids[1 - i].hex,
            )).where((m) => m.body == queued).toList();
            if (messages.length < 2) return false;
            expect(messages, hasLength(2));
            if (messages.singleWhere((m) => m.author == ids[i].hex).status !=
                MessageStatus.delivered) {
              return false;
            }
            final incoming = messages.singleWhere(
              (m) => m.author == ids[1 - i].hex,
            );
            expect(incoming.direction, MessageDirection.incoming);
            final sent = (await stores[1 - i]!.loadMessages(ids[i].hex))
                .singleWhere(
                  (m) => m.body == queued && m.author == ids[1 - i].hex,
                );
            expect(incoming.id, sent.id);
            final route = (await client(
              i,
            ).mailboxPeers()).where((p) => p.isActive).single;
            expect(
              route.transport,
              stacks[1 - i]!.yggdrasilListener!.transport,
            );
          }
          return true;
        });
        String? cid;
        await wait('queued file manifest', () async {
          final received = (await stores[0]!.loadMessages(
            ids[1].hex,
          )).where((m) => m.fileName == fileName);
          if (received.isEmpty) return false;
          expect(received.single.id, queuedFile.id);
          cid = received.single.fileContentId ?? received.single.fileId;
          expect(cid, queuedFile.fileId);
          return cid != null;
        });
        if (!await stores[0]!.hasFile(cid!)) {
          await chats[0]!.downloadContent(ids[1], cid!);
        }
        await wait(
          'file over the recovered mesh',
          () => stores[0]!.hasFile(cid!),
        );
        expect(await stores[0]!.loadFile(cid!), orderedEquals(file));
        expect(
          (await stores[0]!.loadMessages(
            ids[1].hex,
          )).where((m) => m.fileName == fileName),
          hasLength(1),
        );
        await wait('queued file receipt and empty outboxes', () async {
          final sent = await sentFile();
          expect(sent.id, queuedFile.id);
          if (sent.status != MessageStatus.delivered) return false;
          for (final store in stores.values) {
            if ((await store.pendingOutboxFrames()).isNotEmpty) return false;
          }
          return true;
        });
        // Negotiation has already finished. Neither Nostr nor Veil relays
        // are available during calls, group membership and channel sync.
        expect(relay.online, isFalse);
        await exerciseDirectCalls(
          MeshCallMedia(client(0), lib),
          MeshCallMedia(client(1), lib),
          chats[0]!,
          chats[1]!,
          ids[0],
          ids[1],
          services[0],
          services[1],
          () => allowed[0],
          () => allowed[1],
          wait,
        );
        for (final i in [0, 1]) {
          await openGroup(i);
        }
        final owner = groups[0]!, member = groups[1]!;
        final gid = await exerciseGroupChat(owner, member, ids[1], wait);
        await exerciseMeshRoom(
          stand,
          gid,
          owner,
          member,
          client(0),
          client(1),
          wait,
          video: true,
        );
        final room = await stand.exerciseChannel(owner, member, ids[1], wait);
        final streams = {gid: null, room.space: room.channel};
        Future<bool> drained() async {
          for (final store in stores.values) {
            final pending = await store.pendingOutboxFrames();
            if (pending.any(
              (row) => streams.keys.any(
                (id) => row.frameId.startsWith('grp:${id.hex}:'),
              ),
            )) {
              return false;
            }
          }
          return true;
        }

        await wait('group and channel receipts', drained);
        await disconnect('offline before removing member');
        for (final entry in streams.entries) {
          expect(
            await owner.addControlOp(
              entry.key,
              ControlOp.removeMember,
              target: ids[1],
            ),
            isTrue,
          );
          expect(
            await owner.postMessage(
              entry.key,
              'after removal',
              channelId: entry.value,
            ),
            isTrue,
          );
          expect((await member.stateOf(entry.key))!.isMember(ids[1]), isTrue);
        }
        await wait('both removals queued', () async {
          final pending = await stores[0]!.pendingOutboxFrames();
          return streams.keys.every(
            (id) => pending.any(
              (row) =>
                  row.peerHex == ids[1].hex &&
                  row.frameId.startsWith('grp:${id.hex}:'),
            ),
          );
        });
        await pause.delete();
        await wait('reconnected for membership changes', direct);
        await wait('removals acknowledged', () async {
          for (final id in streams.keys) {
            if ((await member.stateOf(id))?.isMember(ids[1]) != false) {
              return false;
            }
          }
          return drained();
        });
        for (final entry in streams.entries) {
          expect(
            await member.postMessage(
              entry.key,
              'revoked reply',
              channelId: entry.value,
            ),
            isFalse,
          );
          final posts = await member.messagesOf(
            entry.key,
            channelId: entry.value,
          );
          // The current ACL hides posts by removed authors. A former
          // member also loses the entire community channel view.
          expect(
            posts.map((m) => m.body),
            entry.value == null ? orderedEquals(['owner post']) : isEmpty,
          );
          final later = (await owner.messagesOf(
            entry.key,
            channelId: entry.value,
          )).singleWhere((m) => m.body == 'after removal');
          // Check the persisted journal independently of view filtering.
          final journal = (await member.load(entry.key))!;
          expect(
            journal.messages.map((m) => m.ref),
            isNot(contains(later.ref)),
          );
        }
        expect(relay.online, isFalse);
        for (final i in [0, 1]) {
          final peer = (await client(
            i,
          ).mailboxPeers()).where((p) => p.isActive).single;
          expect(peer.transport, stacks[1 - i]!.yggdrasilListener!.transport);
          expect(peer.relayCapable, isNot(true));
        }
        allowed[0] = false;
        await chats[0]!.setContactP2POverride(ids[1], ContactP2POverride.deny);
        expect(stacks[0]!.embeddedYggdrasil!.running, isTrue);
        await wait(
          'revoked mesh session',
          () async => !(await client(0).mailboxPeers()).any((p) => p.isActive),
        );
        return;
      }
      expect(left.listener.canAdvertise, isFalse);
      await left.pairLocal(right);
      expect(left.listener.canAdvertise, isTrue);
      await expectLater(
        left.forDial(left.listener.invitationFor(local, local)!.toUri()),
        throwsStateError,
      );
      await caller.joinP2PEndpoint(target);
      final timer = Stopwatch()..start();
      while (!(await caller.peerPnetStatus(remote.nodeId.bytes)).admitted ||
          !(await callee.peerPnetStatus(local.nodeId.bytes)).admitted) {
        if (timer.elapsed.inSeconds > 16) {
          fail('no direct session through profile workers');
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final active = (await caller.mailboxPeers())
          .where((p) => p.isActive)
          .single;
      expect(active.transport, right.listener.transport);
      expect(active.relayCapable, isNot(true));
      final payload = const WireEnvelope.message(
        'embedded mesh',
        id: 'mesh-proof',
      ).encode();
      final received = callee
          .messages()
          .firstWhere((m) => m.src == local.nodeId)
          .timeout(const Duration(seconds: 10));
      await caller.send(remote.nodeId, payload);
      final inbound = await received;
      expect(inbound.provenance.isAuthenticated, isTrue);
      expect(inbound.payload, payload);
      // Add two more links while the first is carrying traffic. C shares
      // its host listener between two separately authorized inbound peers.
      final c = await boot(2);
      final third = c.embeddedYggdrasil!;
      final observer = c.transport as VeilFlutterTransport;
      final extra = BootstrapInvite.parse(await observer.createInvite());
      final toC = third.listener.invitationFor(extra, extra)!.toUri();
      await Future.wait([left.pairLocal(third), right.pairLocal(third)]);
      await expectLater(left.pairLocal(right), throwsStateError);
      await expectLater(
        left.forDial(third.listener.invitationFor(remote, remote)!.toUri()),
        throwsStateError,
      );
      await Future.wait([
        caller.joinP2PEndpoint(toC),
        callee.joinP2PEndpoint(toC),
      ]);
      timer.reset();
      final clients = [caller, callee, observer];
      final invites = [local, remote, extra];
      final meshes = [left, right, third];
      Future<void> checkRoster(int index, List<int> expected) async {
        final expectedRoutes = {
          for (final i in expected)
            invites[i].nodeId: meshes[i].listener.transport,
        };
        while (true) {
          final peers = (await clients[index].mailboxPeers())
              .where((p) => p.isActive)
              .toList();
          if (peers.length == expected.length || timer.elapsed.inSeconds > 16) {
            expect(
              {for (final peer in peers) peer.nodeId: peer.transport},
              expectedRoutes,
              reason: 'routes for profile $index',
            );
            expect(peers.any((p) => p.relayCapable == true), isFalse);
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }

      await Future.wait([
        checkRoster(0, [1, 2]),
        checkRoster(1, [0, 2]),
        checkRoster(2, [0, 1]),
      ]);
      for (var i = 0; i < clients.length; i++) {
        for (final peer in invites.where((item) => item != invites[i])) {
          while (!(await clients[i].peerPnetStatus(
            peer.nodeId.bytes,
          )).admitted) {
            if (timer.elapsed.inSeconds > 16) {
              fail('direct admission for profile $i');
            }
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
        }
      }
      Future<void> startChat(int i) async {
        final store = stores[i]!;
        for (final invite in invites) {
          if (invite != invites[i]) {
            await store.upsertContact(
              Contact(nodeId: invite.nodeId, status: ContactStatus.accepted),
            );
          }
        }
        final chat = chats[i] =
            MessagingService(clients[i], store, anonymous: false)
              ..ratchet = ratchetPersistenceFor(stacks[i], store)
              ..start();
        groups[i] = await stand.groups(
          i,
          invites[i].nodeId,
          clients[i],
          store,
          chat,
        );
      }

      for (final i in [0, 1, 2]) {
        await startChat(i);
      }
      Future<void> until(String stage, Future<bool> Function() ready) async {
        final elapsed = Stopwatch()..start();
        while (!await ready()) {
          if (elapsed.elapsed.inSeconds > 25) {
            fail(stage);
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }

      // The direct transport accepts sends before delivery is known.
      // Exercise the same durable outbox and receipts as a cold app start.
      final pending = {
        for (final source in [0, 1, 2])
          for (final destination in [0, 1, 2])
            if (source != destination)
              (source, destination): 'mesh-$source-$destination',
      };
      final witnessed = <(int, int)>{};
      final taps = [
        for (var i = 0; i < clients.length; i++)
          clients[i].messages().listen((message) {
            final envelope = WireEnvelope.decode(message.payload);
            if (envelope.kind != WireKind.message ||
                !pending.containsValue(envelope.body)) {
              return;
            }
            final source = invites.indexWhere(
              (item) => item.nodeId == message.src,
            );
            expect(message.provenance.isAuthenticated, isTrue);
            expect(pending[(source, i)], envelope.body);
            witnessed.add((source, i));
          }),
      ];
      try {
        await Future.wait([
          for (final entry in pending.entries)
            chats[entry.key.$1]!.sendText(
              invites[entry.key.$2].nodeId,
              entry.value,
            ),
        ]);
        for (final entry in pending.entries) {
          final (from, to) = entry.key;
          final source = invites[from].nodeId.hex;
          final target = invites[to].nodeId.hex;
          await until('delivery receipt for ${entry.value}', () async {
            final sent = (await stores[from]!.loadMessages(
              target,
            )).where((m) => m.body == entry.value).single;
            if (sent.status != MessageStatus.delivered) return false;
            final inbox = await stores[to]!.loadMessages(source);
            final received = inbox.where((m) => m.body == entry.value).single;
            expect(received.id, sent.id);
            expect(received.author, source);
            expect(received.direction, MessageDirection.incoming);
            return true;
          });
        }
      } finally {
        for (final tap in taps) {
          await tap.cancel();
        }
      }
      expect(witnessed, unorderedEquals(pending.keys));
      stdout.writeln(
        'Six delivered messages through three concurrent mesh links',
      );
      final owner = groups[0]!;
      final gid = await owner.createGroup('Concurrent mesh');
      for (final invite in invites.skip(1)) {
        expect(
          await owner.addControlOp(
            gid,
            ControlOp.addMember,
            target: invite.nodeId,
            role: GroupRole.member,
          ),
          isTrue,
        );
      }
      for (final group in groups.values) {
        await until('full group roster', () async {
          final state = await group.stateOf(gid);
          return state != null &&
              invites.every((i) => state.isMember(i.nodeId));
        });
      }
      expect(await owner.postMessage(gid, 'before lock'), isTrue);
      for (final group in groups.values) {
        await until(
          'owner post',
          () async =>
              (await group.messagesOf(gid)).any((m) => m.body == 'before lock'),
        );
      }
      await stores[0]!.putSetting(yggdrasilSetting, '0');
      await expectLater(left.forDial(target), throwsStateError);
      expect(left.running, isFalse);
      expect(left.listener.canAdvertise, isFalse);
      await stores[0]!.putSetting(yggdrasilSetting, '1');
      await stop(0);
      expect(right.running, isTrue);
      expect(third.running, isTrue);
      timer.reset();
      await Future.wait([
        checkRoster(1, [2]),
        checkRoster(2, [1]),
      ]);
      expect(await groups[1]!.postMessage(gid, 'survivor-b'), isTrue);
      expect(await groups[2]!.postMessage(gid, 'survivor-c'), isTrue);
      for (final group in groups.values) {
        await until(
          'group posts after owner lock',
          () async => (await group.messagesOf(gid)).length >= 3,
        );
        expect(
          (await group.messagesOf(gid)).map((m) => m.body),
          unorderedEquals(['before lock', 'survivor-b', 'survivor-c']),
        );
      }
      final again = (await boot(0, fresh: false)).embeddedYggdrasil!;
      expect(again.publicKey, left.publicKey);
      expect(again.listener.transport, left.listener.transport);
      expect(
        Uri.parse(again.listener.transport).host,
        Uri.parse(left.listener.transport).host,
      );
      expect(again.pid, isNot(left.pid));
      // Both surviving processes and their listeners remain in place.
      clients[0] = stacks[0]!.transport as VeilFlutterTransport;
      meshes[0] = again;
      await startChat(0);
      await Future.wait([again.pairLocal(right), again.pairLocal(third)]);
      await Future.wait([
        clients[0].joinP2PEndpoint(target),
        clients[0].joinP2PEndpoint(toC),
      ]);
      timer.reset();
      await Future.wait([
        checkRoster(0, [1, 2]),
        checkRoster(1, [0, 2]),
        checkRoster(2, [0, 1]),
      ]);
      await groups[0]!.nudgeGroupSync(gid);
      await until(
        'missed posts at the returning owner',
        () async => (await groups[0]!.messagesOf(gid)).length >= 3,
      );
      await groups[0]!.nudgeGroupSync(gid);
      expect(await groups[0]!.postMessage(gid, 'after return'), isTrue);
      for (final group in groups.values) {
        await until(
          'post after return',
          () async => (await group.messagesOf(
            gid,
          )).any((m) => m.body == 'after return'),
        );
        expect(
          (await group.messagesOf(gid)).map((m) => m.body),
          unorderedEquals([
            'before lock',
            'survivor-b',
            'survivor-c',
            'after return',
          ]),
        );
      }
      stdout.writeln('Group converged on all profiles after owner restart');
      await stop(2);
      await stop(0);
      await stop(1);
      final cold = (await boot(0, fresh: false)).embeddedYggdrasil!;
      final reloaded = await boot(1, fresh: false);
      final restored = reloaded.embeddedYggdrasil!;
      expect(restored.listener.transport, right.listener.transport);
      await cold.pairLocal(restored);
      final restartedCaller = stacks[0]!.transport as VeilFlutterTransport;
      final restartedReceiver = reloaded.transport as VeilFlutterTransport;
      await restartedCaller.joinP2PEndpoint(target);
      timer.reset();
      while (!(await restartedCaller.peerPnetStatus(
        remote.nodeId.bytes,
      )).admitted) {
        if (timer.elapsed.inSeconds > 16) {
          fail('stored endpoint failed after cold unlock');
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final reply = const WireEnvelope.message(
        'after cold unlock',
        id: 'mesh-reply',
      ).encode();
      final response = restartedCaller
          .messages()
          .firstWhere((m) => m.src == remote.nodeId)
          .timeout(const Duration(seconds: 10));
      await restartedReceiver.send(local.nodeId, reply);
      final delivered = await response;
      expect(delivered.provenance.isAuthenticated, isTrue);
      expect(delivered.payload, reply);
      await stop(0);
      await stop(1);
    },
    skip: worker == null || veil == null,
    timeout: Timeout(
      Duration(
        minutes: soakRoom
            ? 40
            : handover || sustainCalls
            ? 6
            : 3,
      ),
    ),
  );
}
