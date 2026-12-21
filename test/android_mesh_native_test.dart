import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_yggdrasil.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/storage/hv_native.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/veil_native.dart';

import 'support/fake_setting_storage.dart';
import 'support/isolated_chat.dart';

void main() {
  final env = Platform.environment;
  final package = env['XV_MESH_QA'];
  test(
    'Android resumes a Veil attachment after embedded mesh handover',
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
            'run-as $package cat files/state 2>/dev/null || run-as $package test ! -f files/state',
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
      final self = mesh.listener.invitationFor(mac.invite, mac.invite)!.toUri();
      final remote = BootstrapInvite.parse(ready['invite'] as String);
      final peer = remote.nodeId;
      final chat = await stand.chatWithId(
        mac.client,
        mac.path,
        peer,
        p2pStreamAllowed: (id) async => id == peer,
      );
      await mesh.acceptSignedEndpoint(remote, peer, () async => true);
      await adb([
        'shell',
        'echo ${base64Encode(utf8.encode(self))} | base64 -d | run-as $package tee files/tmp >/dev/null && run-as $package mv files/tmp files/peer',
      ]);
      final configured = await status('configured');
      if (configured['dial'] == false) {
        await mac.client.joinP2PEndpoint(remote.toUri());
      }
      final timer = Stopwatch()..start();
      while (!(await mac.client.peerPnetStatus(peer.bytes)).admitted) {
        if (timer.elapsed.inSeconds > 60) fail('No admission');
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      expect(
        (await mac.client.mailboxPeers())
            .where((p) => p.isActive)
            .single
            .transport,
        remote.transport,
      );
      final bytes = Uint8List(8 * 1024 * 1024 + 17);
      for (var i = 0; i < bytes.length; i++) {
        bytes[i] = (i * 31 + (i >> 16)) & 255;
      }
      final reads = <(int, int)>[];
      final cid = await chat.service.sendFileStreaming(
        peer,
        'handover.bin',
        bytes.length,
        (offset, length) async {
          reads.add((offset, length));
          return Uint8List.sublistView(bytes, offset, offset + length);
        },
        close: () async {},
      );
      final partial = await status('partial');
      final pause = await File(env['XV_MESH_PAUSE']!).create();
      expect(partial['cid'], cid);
      await status('offline');
      await adb(['reverse', '--remove', 'tcp:$usb']);
      await adb(['shell', 'run-as', package, 'touch', 'files/switch']);
      await status('bridged');
      expect(mesh.listener.canAdvertise, isTrue);
      reads.clear();
      await pause.delete();
      final done = await status('passed');
      expect(done['pid'], ready['pid']);
      expect(done['cid'], cid);
      expect(done['id'], partial['id']);
      final rows = await chat.store.loadMessages(peer.hex);
      expect(rows, hasLength(2));
      expect(rows.singleWhere((m) => m.fileId == cid).id, done['id']);
      expect(
        rows.singleWhere((m) => m.body == 'Android verified').body,
        'Android verified',
      );
      expect(await chat.store.pendingOutboxFrames(), isEmpty);
      final offsets = reads.where((r) => r.$2 > 4096).map((r) => r.$1);
      expect(offsets, isNotEmpty);
      expect(offsets, everyElement(greaterThanOrEqualTo(256 * 1024)));
      stdout.writeln('Resumed from ${offsets.first} bytes');
      expect(
        (await adb(['shell', 'ps', '-A', '-o', 'PID'])).split(RegExp(r'\s+')),
        isNot(contains('${done["pid"]}')),
      );
    },
    skip: package == null,
    timeout: const Timeout(Duration(minutes: 6)),
  );
}
