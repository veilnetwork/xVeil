import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/veil_library.dart';
import 'package:xveil/data/node/volunteer_relay.dart';
import 'package:xveil/domain/chat.dart';
import 'support/isolated_chat.dart';

Future<void> until(String reason, Future<bool> Function() ready) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < const Duration(seconds: 65)) {
    if (await ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 350));
  }
  fail(reason);
}

void main() {
  final env = Platform.environment;
  final package = env['XV_ANDROID_QA'];
  final lan = env['XV_MAC_LAN'];
  final path = env['VEIL_FFI_DYLIB'];
  test(
    'Android restarts offline then exchanges queued chat via one Mac volunteer',
    () async {
      expect(
        package!,
        matches(RegExp(r'^network[.]veil[.]xveil[.]qa[.]p0[0-9]+$')),
      );
      final address = InternetAddress(lan!);
      expect(address.isLoopback, isFalse);
      Future<String> shell(String command, {bool optional = false}) async {
        final result = await Process.run('adb', [
          'shell',
          command,
        ]).timeout(const Duration(seconds: 20));
        if (!optional && result.exitCode != 0) {
          fail('ADB failure: ${result.stderr}');
        }
        return (result.stdout as String).trim();
      }

      Future<void> stop() async {
        await shell('am force-stop $package');
        expect(await shell('pidof $package', optional: true), isEmpty);
      }

      Future<void> start(Map<String, String> input) async {
        final payload = base64.encode(utf8.encode(jsonEncode(input)));
        await shell(
          'echo $payload | base64 -d | run-as $package tee files/command',
        );
        await shell('am start -W -n $package/network.veil.xveil.MainActivity');
      }

      Future<Map> status(String phase) async {
        Map values = {};
        await until('Android did not reach $phase', () async {
          final data = await shell(
            'run-as $package cat files/result',
            optional: true,
          );
          if (!data.startsWith('{')) return false;
          values = jsonDecode(data) as Map;
          if (values['phase'] == 'failed') fail('Android: $values');
          return values['phase'] == phase;
        });
        return values;
      }

      await shell('run-as $package mkdir -p files');
      await shell('run-as $package test ! -e files/phone.hv');
      addTearDown(stop);
      final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(path!));
      final stand = IsolatedChatStand(lib, ['201::1', '201::2']);
      final mac = await stand.start(1);
      final command = {'peer': mac.invite.nodeId.hex};
      final interrupt = env['XV_ANDROID_INTERRUPT'] == '1';
      await start({...command, if (interrupt) 'interrupt': '1'});
      final first = await status(interrupt ? 'open' : 'queued');
      final phone = NodeId.fromHex(first['id'] as String);
      final id = first['message'] as String;
      debugPrint(
        'Android persisted the offline message. External power ${first["externalPower"]}',
      );
      expect(first['before'], 'absent');
      debugPrint('Android internet check ${first["internet"]}');
      await stop();

      final chat = await stand.chatWithId(mac.client, mac.path, phone);
      expect(await chat.store.loadMessages(phone.hex), isEmpty);
      final parent = await Directory.systemTemp.createTemp('xv-phone-');
      addTearDown(() => parent.delete(recursive: true));
      final socket = await ServerSocket.bind(address, 0);
      final port = socket.port;
      await socket.close();
      final relay = await VolunteerRelay.start(
        parent: parent,
        address: address,
        port: port,
        seconds: 210,
        permitted: () => true,
        lib: lib,
      );
      addTearDown(relay.stop);
      await mac.client.joinInvite(relay.invite.toUri());
      Future<bool> onlyRelay() async {
        final peers = (await mac.client.peers()).where((p) => p.isActive);
        return peers.length == 1 &&
            peers.single.nodeId == relay.invite.nodeId &&
            peers.single.relayCapable == true;
      }

      await until('Mac relay unavailable', onlyRelay);
      expect(await relay.reachableOffer(owner: mac.invite.nodeId), isNull);
      await start({...command, 'message': id, 'relay': relay.invite.toUri()});
      await until('queued message missing on Mac', () async {
        final data = await shell(
          'run-as $package cat files/result',
          optional: true,
        );
        if (data.startsWith('{') && jsonDecode(data)['phase'] == 'failed') {
          fail(data);
        }
        return (await chat.store.loadMessageById(phone.hex, id))?.body ==
            'Android offline';
      });
      await chat.service.sendText(phone, 'Mac reply');
      final reply = (await chat.store.loadMessages(
        phone.hex,
      )).singleWhere((m) => m.body == 'Mac reply');
      expect(reply.id, isNot(id));
      final received = await status('received');
      expect(received['reply'], reply.id);
      expect(received['before'], 'absent');
      expect(received['after'], 'connected');
      expect(
        (await relay.reachableOffer(owner: mac.invite.nodeId))?.uri,
        relay.invite.toUri(),
      );
      await until(
        'missing Android receipt',
        () async =>
            (await chat.store.loadMessageById(phone.hex, reply.id))?.status ==
            MessageStatus.delivered,
      );
      expect(await onlyRelay(), isTrue);
      await shell('run-as $package touch files/finish');
      final last = await status('passed');
      expect(last['id'], phone.hex);
      expect(last['message'], id);
      expect(last['reply'], reply.id);
      await chat.close();
      final history = await stand.chatWithId(
        mac.client,
        mac.path,
        phone,
        reopen: true,
      );
      expect(
        (await history.store.loadMessages(phone.hex)).map((m) => m.id),
        unorderedEquals([id, reply.id]),
      );
      await history.close();
      await relay.stop();
      expect(await parent.list().isEmpty, isTrue);
    },
    skip:
        package == null ||
        lan == null ||
        path == null ||
        env['HIDDEN_VOLUME_FFI_DYLIB'] == null,
    timeout: const Timeout(Duration(minutes: 15)),
  );
}
