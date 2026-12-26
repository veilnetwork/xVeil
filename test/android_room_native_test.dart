import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/embedded_yggdrasil.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/storage/hv_native.dart';
import 'package:xveil/data/transport/veil_native.dart';

import 'support/fake_setting_storage.dart';
import 'support/isolated_chat.dart';
import 'support/phone_room.dart';

void main() {
  final env = Platform.environment;
  final dir = env['XV_PHONE_ROOM'];
  test(
    'Android and two desktop profiles exchange direct group video',
    () async {
      final index = int.parse(env['XV_PHONE_ROLE']!);
      expect(index, anyOf(1, 2));
      final package = env['XV_MESH_QA']!;
      expect(package, matches(r'^network\.veil\.qa\.meshprobe[0-9]+$'));
      final dylib = env['VEIL_FFI_DYLIB']!;
      expect(ensureVeilClientLoaded(dylibPath: dylib), isTrue);
      expect(ensureHiddenVolumeLoaded(), isTrue);
      final lib = DynamicLibrary.open(dylib);
      final stand = IsolatedChatStand(lib, ['201::1', '201::2', '201::3']);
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
      final mac = await stand.start(index, listenPort: local);
      mac.client.embeddedMeshDial = mesh.forDial;
      mac.client.embeddedMeshTransport = mesh.describeTransport;
      mesh.bindDevice(mac.invite.nodeId);
      final chat = await stand.chatWithId(mac.client, mac.path, null);
      final group = await stand.groups(
        index,
        mac.invite.nodeId,
        mac.client,
        chat.store,
        chat.service,
      );

      Future<String> shell(String command) async {
        final result = await Process.run('adb', ['shell', command]);
        expect(result.exitCode, 0, reason: result.stderr.toString());
        return result.stdout as String;
      }

      int? worker;
      Future<String> phone(String stage) async {
        String value = '';
        await roomWait('Android $stage', () async {
          final raw = await shell(
            'run-as $package sh -c "if [ -f files/state ]; then cat files/state; fi"',
          );
          if (raw.isEmpty) return false;
          final status = jsonDecode(raw) as Map;
          if (status['stage'] == 'failed') fail('$status');
          if (status['stage'] != stage) return false;
          worker ??= status['pid'] as int;
          expect(status['pid'], worker);
          value = status['value'] as String? ?? '';
          return true;
        });
        return value;
      }

      Future<void> publish(String name, String data) async {
        final tmp = await File('$dir/$name.tmp').writeAsString(data);
        await tmp.rename('$dir/$name');
      }

      Future<List<String>> sync(String stage, String value) async {
        await publish('$stage-$index', value);
        final marker = File('$dir/$stage-ready');
        if (index == 1) {
          final mobile = await phone(stage);
          final second = File('$dir/$stage-2');
          await roomWait(
            'second $stage',
            second.exists,
            seconds: stage == 'invites' ? 125 : 75,
          );
          final message = jsonEncode([
            mobile,
            value,
            await second.readAsString(),
          ]);
          if (stage == 'received' || stage == 'sent') stdout.writeln(message);
          if (stage == 'verified' && value.isNotEmpty) {
            stdout.writeln('In-call RTP: $message');
          }
          final data = base64Encode(utf8.encode(message));
          await shell(
            'echo $data | base64 -d | run-as $package tee files/tmp >/dev/null && run-as $package mv files/tmp files/room-$stage',
          );
          await publish('$stage-ready', message);
          stdout.writeln('Three profiles reached $stage');
        }
        await roomWait(stage, marker.exists);
        return (jsonDecode(await marker.readAsString()) as List).cast<String>();
      }

      await phoneRoom(
        index: index,
        lib: lib,
        mesh: mesh,
        client: mac.client,
        store: chat.store,
        group: group,
        sync: sync,
      );
      if (index == 1) {
        await phone('passed');
        expect(
          (await shell('ps -A -o PID')).split(RegExp(r'\s+')),
          isNot(contains('$worker')),
        );
        stdout.writeln(
          env['XV_ROOM_CHAT'] == 'true'
              ? 'Verified six posts and all RTP on six direct paths'
              : 'Verified 375 packets on each of six direct paths',
        );
      }
    },
    skip: dir == null,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
