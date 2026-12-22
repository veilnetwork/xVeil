import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/data/node/embedded_yggdrasil.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/storage/hv_native.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/veil_native.dart';

import 'package:veil_flutter/veil_flutter.dart' as veil;
import 'package:xveil/state/group_service.dart';

import 'package:shared_preferences/shared_preferences.dart';
import 'support/mesh_history.dart';
import 'support/stand_gate.dart';
import 'support/android_nostr.dart';
import '../tool/mesh_android/discovery.dart';
import 'package:xveil/state/nostr_chat.dart';
import 'support/device_cloud.dart';
import 'support/fake_setting_storage.dart';
import 'support/isolated_chat.dart';
import 'support/mesh_call_media.dart';
import 'support/mesh_peer_calls.dart';
import 'support/stand_services.dart';

void main() {
  final env = Platform.environment;
  final package = env['XV_MESH_QA'];
  final discoveryHost = env['XV_MESH_DISCOVERY'] ?? '';
  final physical = env['XV_MESH_PHYSICAL'] == '1';
  final live = env['XV_MESH_CALLS'] == 'live';
  final calls = live || env['XV_MESH_CALLS'] == '1';
  final history = env['XV_MESH_CLOUD'] == 'history';
  final devices = env['XV_MESH_CLOUD'] == 'devices';
  final pressure = env['XV_MESH_CLOUD'] == 'pressure';
  final restart =
      history || devices || pressure || env['XV_MESH_CLOUD'] == 'restart';
  final cloudMode = restart || env['XV_MESH_CLOUD'] == '1';
  test(
    history
        ? 'Android applies linked history before and after offline restart'
        : devices
        ? 'Android syncs preferences across restart and loses access on key retirement'
        : pressure
        ? 'Android retries cloud sync after restarting with a full outbox'
        : restart
        ? 'Android restarts offline with queued linked device cloud edit'
        : cloudMode
        ? 'Android queues a linked device cloud edit during embedded mesh handover'
        : live
        ? 'Android keeps the active direct video call across USB to Wi-Fi handover'
        : calls
        ? 'Android receives video and calls back over Wi-Fi after Nostr discovery'
        : physical
        ? 'Android resumes an attachment after physical Wi-Fi to cellular to Wi-Fi'
        : discoveryHost.isNotEmpty
        ? 'Android discovers signed mesh addresses over Nostr and resumes an attachment over Wi-Fi'
        : 'Android resumes a Veil attachment after embedded mesh handover',
    () async {
      expect(package!, matches(r'^network\.veil\.qa\.meshprobe[0-9]+$'));
      final usb = int.parse(env['XV_MESH_USB']!);
      final dylib = env['VEIL_FFI_DYLIB']!;
      expect(ensureVeilClientLoaded(dylibPath: dylib), isTrue);
      expect(ensureHiddenVolumeLoaded(), isTrue);
      final stand = IsolatedChatStand(DynamicLibrary.open(dylib), [
        '201::1',
        '201::2',
      ]);
      final profile = FakeSettingStorage();
      await profile.putSetting(yggdrasilSetting, '1');
      final mesh = (await EmbeddedYggdrasil.start(
        profile: profile,
        anonymous: false,
        lanListen: true,
        executable: env['XV_MESH_WORKER']!,
      ))!;
      addTearDown(mesh.close);
      final local = int.parse(
        RegExp(r'\[::1\]:(\d+)').firstMatch(mesh.listener.config)![1]!,
      );
      final mac = await stand.start(1, listenPort: local);
      mac.client.embeddedMeshDial = mesh.forDial;
      mac.client.embeddedMeshTransport = mesh.describeTransport;
      mesh.bindDevice(mac.invite.nodeId);
      Future<String> adb(List<String> args) async {
        final r = await Process.run('adb', args);
        expect(r.exitCode, 0, reason: r.stderr.toString());
        return r.stdout as String;
      }

      String? last;
      Future<Map<String, dynamic>> status(String wanted) async {
        final clock = Stopwatch()..start();
        while (clock.elapsed < const Duration(seconds: 120)) {
          final raw = await adb([
            'shell',
            'run-as $package sh -c "if [ -f files/state ]; then cat files/state; fi"',
          ]);
          if (raw.isEmpty && last == null) {
            if (clock.elapsed.inSeconds > 10) {
              await adb(['shell', 'pidof', package]);
            }
            await Future<void>.delayed(const Duration(milliseconds: 200));
            continue;
          }
          final data = jsonDecode(raw) as Map<String, dynamic>;
          final stage = data['stage'] as String;
          if (stage != last) {
            stdout.writeln('Android $stage');
            last = stage;
          }
          if (stage == 'failed') fail('$data');
          if (stage == wanted) return data;
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        fail('Waiting for $wanted, last $last');
      }

      final ready = await status('ready');
      var remote = BootstrapInvite.parse(ready['invite'] as String);
      final peer = remote.nodeId;
      final chat = await stand.chatWithId(
        mac.client,
        mac.path,
        peer,
        p2pStreamAllowed: (id) async => !cloudMode && id == peer,
      );
      if (cloudMode) {
        await adb([
          'shell',
          'run-as',
          package,
          'touch',
          'files/cloud',
          if (pressure) 'files/pressure',
          if (devices) 'files/devices',
          if (history) 'files/history',
        ]);
      }
      Future<void> put(String name, String value) async {
        await adb([
          'shell',
          'echo ${base64Encode(utf8.encode(value))} | base64 -d | run-as $package tee files/tmp >/dev/null && run-as $package mv files/tmp files/$name',
        ]);
      }

      late String dialer;
      late MeshDiscovery probe;
      if (discoveryHost.isNotEmpty) {
        expect(remote.transport, isNull);
        final host = InternetAddress(discoveryHost);
        final relay = await AndroidNostrStand.start(host);
        final gate = await StandGate.open(
          mac.port,
          bind: host,
          sourceHost: InternetAddress(env['XV_ANDROID_IP']!),
        );
        final code = NostrChatCode.create(mac.invite.nodeId, peer);
        await put(
          'nostr',
          jsonEncode({
            'code': code,
            'calls': calls,
            'live': live,
            'url': relay.url.toString(),
            'pem': relay.pem,
          }),
        );
        await put(
          'peer',
          BootstrapInvite(
            publicKey: mac.invite.publicKey,
            nonce: mac.invite.nonce,
            algo: mac.invite.algo,
            transport: 'tcp://$discoveryHost:${gate.port}',
          ).toUri(),
        );
        await status('checkpoint');
        probe = MeshDiscovery(
          lib: stand.lib,
          client: mac.client,
          chat: chat.service,
          store: chat.store,
          handle: mac.handle!,
          mesh: mesh,
          self: mac.invite,
          peer: peer,
          identity: await File(
            'test/native/fixtures/ratchet_state_identity_1.toml',
          ).readAsString(),
        );
        addTearDown(probe.close);
        await probe.prepare(code, relay.localUrl.toString());
        gate.cut();
        await status('isolated');
        final clock = Stopwatch()..start();
        while ((await mac.client.mailboxPeers()).any((p) => p.isActive)) {
          if (clock.elapsed.inSeconds > 30) fail('Checkpoint link survived');
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        relay.online = true;
        await probe.endpoints.announceLocalEndpoints();
        expect(probe.endpoints.knownEndpoints(peer), isEmpty);
        expect(relay.accepted, isEmpty);
        await put('consent', '1');
        await probe.allow();
        await status('discovered');
        while (true) {
          final signed = await probe.connected();
          if (signed != null) {
            remote = signed;
            dialer = mesh.listensFor(remote) ? 'Android' : 'macOS';
            stdout.writeln('Dial side: $dialer');
            break;
          }
          if (clock.elapsed.inSeconds > 135) fail('Mac signed offer');
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        for (final source in [env['XV_ANDROID_IP']!, relay.localUrl.host]) {
          expect(relay.accepted[source], isNotEmpty);
        }
        relay.online = false;
        stdout.writeln(
          'Signed mesh over Nostr in ${clock.elapsedMilliseconds} ms',
        );
      } else {
        final self = mesh.listener
            .invitationFor(mac.invite, mac.invite)!
            .toUri();
        await mesh.acceptSignedEndpoint(remote, peer, () async => true);
        await put('peer', self);
        final configured = await status('configured');
        expect(configured['dial'], isA<bool>());
        dialer = configured['dial'] == true ? 'Android' : 'macOS';
        stdout.writeln('Dial side: $dialer');
        if (configured['dial'] == false) {
          await mac.client.joinP2PEndpoint(remote.toUri());
        }
        final timer = Stopwatch()..start();
        while (!(await mac.client.peerPnetStatus(peer.bytes)).admitted) {
          if (timer.elapsed.inSeconds > 60) fail('No admission');
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
      expect(
        (await mac.client.mailboxPeers())
            .where((p) => p.isActive)
            .single
            .transport,
        remote.transport,
      );
      final bytes = Uint8List((cloudMode ? 1 : 8) * 1024 * 1024 + 17);
      for (var i = 0; i < bytes.length; i++) {
        bytes[i] = (i * 31 + (i >> 16)) & 255;
      }
      Future<void> waitFor(String stage, Future<bool> Function() ready) async {
        final clock = Stopwatch()..start();
        while (!await ready()) {
          if (clock.elapsed.inSeconds >
              (pressure && stage == 'offline edit' ? 300 : 90)) {
            fail(stage);
          }
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }

      var worker = ready['pid'] as int;
      String? queuedId;
      String? offlineCid;
      Future<List<String>> processes() async =>
          (await adb(['shell', 'ps', '-A', '-o', 'PID'])).split(RegExp(r'\s+'));
      Future<void> switchLink({
        String? group,
        String? note,
        Future<void> Function()? onPaused,
      }) async {
        if (physical) {
          expect(usb, 0);
          expect(discoveryHost, isNotEmpty);
          try {
            await adb(['shell', 'svc', 'wifi', 'disable']);
            final offline = await status('offline');
            expect(offline['mobile'], isTrue);
            queuedId = offline['queuedId'] as String;
            expect(queuedId, isNotEmpty);
            expect(
              (await chat.store.loadMessages(
                peer.hex,
              )).where((m) => m.body == 'Queued on LTE'),
              isEmpty,
            );
            expect(
              await adb(['shell', 'ip', '-4', 'route', 'get', '1.1.1.1']),
              contains('dev rmnet'),
            );
            expect(mesh.listener.canAdvertise, isTrue);
            await onPaused?.call();
          } finally {
            await adb(['shell', 'svc', 'wifi', 'enable']);
          }
          await waitFor('physical Wi-Fi return', () async {
            final route = await adb([
              'shell',
              'ip',
              '-4',
              'route',
              'get',
              discoveryHost,
            ]);
            return route.contains('dev wlan') &&
                route.contains('src ${env['XV_ANDROID_IP']} ');
          });
          await put('switch', '1');
          return;
        }
        final pause = await File(env['XV_MESH_PAUSE']!).create();
        final offline = await status('offline');
        await adb(['reverse', '--remove', 'tcp:$usb']);
        if (restart) {
          final previous = (await adb(['shell', 'pidof', package])).trim();
          expect(previous, matches(r'^[0-9]+$'));
          expect(offline['frames'], isNotEmpty);
          if (pressure) {
            final frames = (offline['frames'] as List).cast<String>().toSet();
            final transfers = frames.where(
              (id) => id.startsWith('grpc:') && id.endsWith(':0'),
            );
            expect(
              transfers.any((id) {
                final prefix = id.substring(0, id.length - 1);
                return List.generate(
                  256,
                  (i) => '$prefix$i',
                ).every(frames.contains);
              }),
              isTrue,
              reason: 'Missing pressure transfer',
            );
            stdout.writeln('Android pending frames: ${frames.length}');
          }
          await adb(['shell', 'am', 'force-stop', package]);
          await waitFor('previous Android processes stopped', () async {
            final pids = await processes();
            return !pids.contains(previous) && !pids.contains('$worker');
          });
          await adb(['shell', 'run-as', package, 'touch', 'files/restart']);
          await adb([
            'shell',
            'am',
            'start',
            '-n',
            '$package/network.veil.qa.meshprobe.MainActivity',
          ]);
          final restored = await status('bridged');
          expect(
            (await adb(['shell', 'pidof', package])).trim(),
            isNot(previous),
          );
          expect(restored['pid'], isNot(worker));
          worker = restored['pid'] as int;
          expect(restored['device'], peer.hex);
          expect(restored['transport'], remote.transport);
          expect(restored['group'], group);
          expect(restored['id'], note);
          expect(
            restored['frames'],
            unorderedEquals(offline['frames'] as List),
          );
          offlineCid = restored['edit'] as String;
        } else {
          await adb(['shell', 'run-as', package, 'touch', 'files/switch']);
          await status('bridged');
        }
        expect(mesh.listener.canAdvertise, isTrue);
        await onPaused?.call();
        await pause.delete();
      }

      if (calls) {
        final session = MeshPeerCalls(
          MeshCallMedia(mac.client, stand.lib),
          chat.service,
          peer,
          probe.endpoints,
        );
        addTearDown(session.close);
        Future<void> moveToWifi() async {
          // Keep the worker offline across at least one five-second heartbeat.
          await switchLink(
            onPaused: live
                ? () => Future<void>.delayed(const Duration(seconds: 6))
                : null,
          );
          if (live) await put('wifi-ready', '1');
          final rejoined = await status('rejoined');
          stdout.writeln(
            'Wi-Fi uplink ${rejoined['uplinkMs']}ms, admitted ${rejoined['admittedMs']}ms',
          );
          await waitFor(
            'Wi-Fi peer',
            () async =>
                (await probe.connected())?.transport == remote.transport,
          );
        }

        for (final video in [true, false]) {
          final kind = video ? 'video' : 'voice';
          if (!video) {
            if (!live) await moveToWifi();
            await put('voice-ready', '1');
          }
          await session.connect(caller: video, video: video);
          await status('$kind-active');
          await put('$kind-start', '1');
          await session.exchange(video: video, phone: false);
          await status('$kind-received');
          if (live && video) {
            await put('handover', '1');
            final gap = await session.handover(
              phone: false,
              switchLink: moveToWifi,
              barrier: (stage) async {
                await status(stage);
                await put(stage, '1');
              },
            );
            final phone = await status('wifi-received');
            expect(gap, greaterThanOrEqualTo(6000));
            expect(phone['gap'], greaterThanOrEqualTo(6000));
            stdout.writeln(
              'Same video call, longest packet gap Mac ${gap}ms, Android ${phone['gap']}ms',
            );
          }
          await put('$kind-end', '1');
          await session.finish(caller: video);
          stdout.writeln(
            'Direct $kind finished, verified ${session.verifiedPackets} packets',
          );
        }
        expect((await status('passed'))['pid'], worker);
        expect(await chat.store.pendingOutboxFrames(), isEmpty);
        expect(await processes(), isNot(contains('$worker')));
        return;
      }

      late String cid;
      late String fileId;
      final reads = <(int, int)>[];
      if (cloudMode) {
        MeshHistory? projection;
        if (history) {
          SharedPreferences.setMockInitialValues({});
          await MeshHistory.seed(chat.store);
          projection = await MeshHistory.open(
            stand.lib,
            await File(
              'test/native/fixtures/ratchet_state_identity_1.toml',
            ).readAsString(),
            mac.invite.nodeId,
            mac.client,
            chat.store,
            chat.service,
          );
          addTearDown(projection.scope.dispose);
        }
        final primary =
            projection?.group ??
            await stand.groups(
              1,
              mac.invite.nodeId,
              mac.client,
              chat.store,
              chat.service,
            );
        final phrase = veil.generateMasterPhrase();
        final bundle = veil.createHybrid512SovereignBundle(phrase);
        await chat.store.storeFile(
          GroupService.kSovereignBundleSetting,
          bundle,
        );
        final lib = stand.lib;
        final staging = Directory.systemTemp.path;
        if (devices) {
          await chat.store.saveNodeConfig(
            await File(
              'test/native/fixtures/ratchet_state_identity_1.toml',
            ).readAsString(),
          );
          expect(
            await RealVeilStack.ensureSovereignIdentity(
              chat.store,
              stagingBase: staging,
              identityPhrase: phrase,
              lib: lib,
            ),
            isNotNull,
          );
          expect(
            await RealVeilStack.delegateDeviceIntoDocument(
              chat.store,
              secret: phrase,
              devicePubkey: remote.publicKey,
              stagingBase: staging,
              lib: lib,
            ),
            DeviceDelegation.delegated,
          );
        }
        Future<void> checkDocument({required bool retired}) async {
          final doc = (await RealVeilStack.storedSovereignDocument(
            chat.store,
            strict: true,
          ))!;
          final identity = EmbeddedNode.identityDocumentNodeId(doc, lib: lib);
          expect(
            EmbeddedNode.identityDocumentAuthorizes(
              document: doc,
              nodeId: identity,
              publicKey: remote.publicKey,
              lib: lib,
            ),
            !retired,
          );
          expect(
            EmbeddedNode.identityDocumentDeviceRevoked(
              document: doc,
              nodeId: identity,
              deviceId: peer.bytes,
              localDocument: true,
              lib: lib,
            ),
            retired,
          );
        }

        if (devices) await checkDocument(retired: false);
        final signer = NativeSovereignGroupSigner.openBundle(bundle, phrase);
        try {
          expect(await primary.linkDevice(peer, sovereign: signer), isTrue);
        } finally {
          signer.close();
        }
        final gid = (await primary.deviceGroupIdHex())!;
        expect(gid, matches(r'^[0-9a-f]{64}$'));
        await put('group', gid);
        expect((await status('linked'))['group'], gid);
        expect(await primary.isMyDeviceOrMaster(peer), isTrue);
        if (devices) {
          expect(await primary.postPresentationSetting('locale', 'ru'), isTrue);
        }
        await projection?.setLocale();
        final cloud = await openStandCloud(primary, chat.service, chat.store);
        final first = await cloud.saveTextNote(
          title: 'Mesh',
          body: 'Mac original',
        );
        final copy = await status('copied');
        expect(copy['id'], first.id);
        expect(copy['cid'], first.contentId);
        await waitFor(
          'first receipts',
          () async => (await chat.store.pendingOutboxFrames()).isEmpty,
        );
        await switchLink(
          group: gid,
          note: first.id,
          onPaused: () async {
            expect((await cloud.listItems()).single.contentId, first.contentId);
            if (history) await MeshHistory.seed(chat.store, extra: true);
          },
        );
        if (pressure) {
          await waitFor(
            'reconnect',
            () async => (await mac.client.peerPnetStatus(peer.bytes)).admitted,
          );
          expect(await primary.pullFromMyDevices(), 1);
        }
        await waitFor(
          'offline edit',
          () async =>
              (await cloud.listItems()).single.contentId != first.contentId,
        );
        final edit = (await cloud.listItems()).single;
        if (restart) expect(edit.contentId, offlineCid);
        expect(edit.id, first.id);
        expect(edit.revision, first.revision + 1);
        expect(cloud.noteHeads(edit).single.contentId, edit.contentId);
        expect(
          await cloud.loadTextNote(edit),
          '0123456789abcdef' * 32768 + 'Android offline',
        );
        if (devices) {
          await waitFor(
            'offline preference',
            () => standHasPreference(primary, 'show_reactions', '0'),
          );
        }
        if (projection != null) {
          await waitFor(
            'reactions controller',
            () async => projection!.reactionsHidden,
          );
          expect(await MeshHistory.mismatch(chat.store, 3), isNull);
        }
        final file = await cloud.importContent(
          name: 'replica.bin',
          size: bytes.length,
          readRange: (offset, length) async =>
              Uint8List.sublistView(bytes, offset, offset + length),
        );
        cid = file.contentId!;
        fileId = file.id;
        final replicated = await status('replicated');
        expect(replicated['edit'], edit.contentId);
        if (restart) {
          expect(replicated['rejoinMs'], isNonNegative);
          stdout.writeln(
            'Admission after restart ($dialer dial): ${replicated['rejoinMs']} ms',
          );
        }
        if (history) {
          String? lastIssue;
          await waitFor('read, rename and call from Android', () async {
            final issue = await MeshHistory.mismatch(
              chat.store,
              3,
              updated: true,
            );
            if (issue != lastIssue) {
              stdout.writeln('Mac history projection: $issue');
              lastIssue = issue;
            }
            return issue == null;
          });
        }
        await waitFor(
          'replication receipts',
          () async => (await chat.store.pendingOutboxFrames()).isEmpty,
        );
        if (devices) {
          expect(
            await RealVeilStack.revokeDeviceFromDocument(
              chat.store,
              secret: phrase,
              deviceId: peer.bytes,
              stagingBase: staging,
              lib: lib,
            ),
            DocumentRevocation.tombstoned,
          );
          await checkDocument(retired: true);
          expect(await primary.otherDeviceIds(), contains(peer));
          expect(await primary.isMyDeviceOrMaster(peer), isFalse);
          expect(await primary.addressableOwnDevices(), isNot(contains(peer)));
          final retiredDecision = Completer<bool>();
          chat.service.onGroupContentRequest = (sender, json) async {
            final accepted = await primary.handleContentRequest(json);
            if (sender == peer &&
                json.contains(cid) &&
                !retiredDecision.isCompleted) {
              retiredDecision.complete(accepted);
            }
          };
          await adb(['shell', 'run-as', package, 'touch', 'files/retired']);
          expect(
            await retiredDecision.future.timeout(const Duration(seconds: 30)),
            isFalse,
          );
          stdout.writeln('Denied retired key before group removal');
        }
        primary.onMemberRevoked = (device) async {
          await chat.service.dropPendingFramesFor(device);
        };
        final authority = NativeSovereignGroupSigner.openBundle(bundle, phrase);
        try {
          expect(
            await primary.revokeDevice(peer, sovereign: authority),
            isTrue,
          );
        } finally {
          authority.close();
        }
        expect(await primary.isMyDeviceOrMaster(peer), isFalse);
        expect(await primary.addressableOwnDevices(), isNot(contains(peer)));
        final secret = await cloud.saveTextNote(
          itemId: edit.id,
          title: edit.name,
          body: 'Mac after removal',
          expectedRevision: edit.revision,
          expectedContentId: edit.contentId,
        );
        expect(await cloud.loadTextNote(secret), 'Mac after removal');
        expect(await chat.store.pendingOutboxFrames(), isEmpty);
        final decision = Completer<bool>();
        chat.service.onGroupContentRequest = (sender, json) async {
          final accepted = await primary.handleContentRequest(json);
          if (sender == peer &&
              json.contains(secret.contentId!) &&
              !decision.isCompleted) {
            decision.complete(accepted);
          }
        };
        await put('probe', secret.contentId!);
        expect(
          await decision.future.timeout(const Duration(seconds: 30)),
          isFalse,
        );
        await adb(['shell', 'run-as', package, 'touch', 'files/denied']);
      } else {
        cid = (await chat.service.sendFileStreaming(
          peer,
          'handover.bin',
          bytes.length,
          (offset, length) async {
            reads.add((offset, length));
            return Uint8List.sublistView(bytes, offset, offset + length);
          },
          close: () async {},
        ))!;
        final partial = await status('partial');
        expect(partial['cid'], cid);
        fileId = partial['id'] as String;
        await switchLink(onPaused: () async => reads.clear());
      }
      final done = await status('passed');
      expect(done['pid'], worker);
      expect(done['cid'], cid);
      expect(done['id'], fileId);
      final rows = await chat.store.loadMessages(peer.hex);
      expect(await chat.store.pendingOutboxFrames(), isEmpty);
      if (cloudMode) {
        expect(rows, isEmpty);
      } else {
        expect(rows, hasLength(physical ? 3 : 2));
        if (physical) {
          expect(
            rows.singleWhere((m) => m.body == 'Queued on LTE').id,
            queuedId,
          );
        }
        expect(rows.singleWhere((m) => m.fileId == cid).id, done['id']);
        expect(
          rows.singleWhere((m) => m.body == 'Android verified').body,
          'Android verified',
        );

        final offsets = reads.where((r) => r.$2 > 4096).map((r) => r.$1);
        expect(offsets, isNotEmpty);
        expect(offsets, everyElement(greaterThanOrEqualTo(256 * 1024)));
        stdout.writeln('Resumed from ${offsets.first} bytes');
      }
      expect(await processes(), isNot(contains('$worker')));
    },
    skip: package == null,
    timeout: Timeout(Duration(minutes: pressure ? 8 : 6)),
  );
}
