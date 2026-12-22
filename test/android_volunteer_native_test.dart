import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/embedded_node.dart' show BootstrapPeerCfg;
import 'package:xveil/data/node/node_controller.dart';
import 'package:xveil/data/node/veil_library.dart';
import 'package:xveil/data/node/volunteer_relay.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/nostr_mail.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/state/nostr_chat.dart';
import 'package:xveil/state/volunteer_session.dart';

import 'support/android_nostr.dart';
import 'support/isolated_chat.dart';
import 'support/stand_gate.dart';

Future<void> until(
  String reason,
  Future<bool> Function() ready, {
  int seconds = 125,
  Duration interval = const Duration(milliseconds: 350),
}) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < Duration(seconds: seconds)) {
    if (await ready()) return;
    await Future<void>.delayed(interval);
  }
  fail(reason);
}

void main() {
  final env = Platform.environment;
  final package = env['XV_ANDROID_QA'];
  final lan = env['XV_MAC_LAN'];
  final path = env['VEIL_FFI_DYLIB'];
  final nostr = env['XV_ANDROID_NOSTR'] == '1';
  final groups = nostr && env['XV_ANDROID_NOSTR_GROUPS'] == '1';
  final transition = env['XV_ANDROID_HANDOVER'] == '1';
  final seconds = int.parse(env['XV_ANDROID_RELAY_SECONDS'] ?? '0');
  test(
    seconds > 0
        ? 'Two offline Mac clients recover through an Android Wi-Fi volunteer'
        : nostr
        ? 'Android and Mac restart and exchange queued chat via Nostr alone'
        : transition
        ? 'Android queues after volunteer shutdown and reconnects to a pinned relay'
        : 'Android restarts offline then exchanges queued chat via one Mac volunteer',
    () async {
      expect(
        package!,
        matches(RegExp(r'^network[.]veil[.]xveil[.]qa[.]p0[0-9]+$')),
      );
      final address = InternetAddress(lan!);
      final cellular = env['XV_CELLULAR_WSS'];
      final identity = cellular == null ? null : env['XV_CELLULAR_IDENTITY']!;
      expect(address.isLoopback, cellular != null);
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

      void Function(Map)? progress;
      Future<Map> status(String phase) async {
        Map values = {};
        await until(
          'Android did not reach $phase',
          () async {
            final data = await shell(
              'run-as $package cat files/result',
              optional: true,
            );
            if (!data.startsWith('{')) return false;
            values = jsonDecode(data) as Map;
            if (values['phase'] == 'failed') fail('Android: $values');
            progress?.call(values);
            return values['phase'] == phase;
          },
          seconds: phase == 'serving'
              ? 45 * 60
              : cellular != null && phase == 'group'
              ? 490
              : cellular != null && phase == 'received'
              ? 245
              : 125,
          interval: phase == 'serving'
              ? const Duration(seconds: 2)
              : const Duration(milliseconds: 350),
        );
        return values;
      }

      await shell('run-as $package mkdir -p files');
      await shell('run-as $package test ! -e files/phone.hv');
      addTearDown(stop);
      final lib = verifiedVeilLibrary(lib: DynamicLibrary.open(path!));
      final stand = IsolatedChatStand(lib, ['201::1', '201::2', '201::3']);
      if (seconds > 0) {
        expect(nostr, isFalse);
        final phone = env['XV_ANDROID_IP']!;
        final background = env['XV_ANDROID_RELAY_BACKGROUND'] == '1';
        final freeze = env['XV_ANDROID_RELAY_FREEZE'] == '1';
        final reuse = env['XV_ANDROID_RELAY_REUSE'] == '1';
        await start({
          if (freeze) 'freeze': '1',
          if (reuse) 'reuse': 'create',
          'host': phone,
          'seconds': '$seconds',
          if (background) 'background': '1',
        });
        Future<void> pause() async {
          final top = await shell(
            'dumpsys activity activities | grep -E "mResumedActivity:|topResumedActivity="',
          );
          expect(top, contains('$package/'));
          await shell('run-as $package touch files/background');
          await shell(
            'am start -a android.intent.action.MAIN -c android.intent.category.HOME',
          );
          await status('paused');
          debugPrint('Android volunteer paused. Starting background traffic.');
        }

        Future<void> idle(Future<void> Function() traffic) async {
          expect(background && !freeze && !reuse, isTrue);
          final pid = await shell('pidof $package');
          expect(pid, matches(RegExp(r'^[1-9][0-9]*$')));
          expect(await shell('cmd deviceidle get force'), 'false');
          expect(await shell('cmd deviceidle get deep'), 'ACTIVE');
          expect(await shell('cmd deviceidle get charging'), 'true');
          Future<bool> inDoze() async =>
              await shell('cmd deviceidle get deep') == 'IDLE' &&
              await shell('cmd deviceidle get force') == 'true' &&
              (await shell('dumpsys power')).contains('mDeviceIdleMode=true');

          // The device shell also releases forced idle if the host goes away.
          final watchdog = Process.run('adb', [
            'shell',
            "trap 'cmd deviceidle unforce' EXIT; "
                'cmd deviceidle force-idle deep && sleep 25',
          ]);
          try {
            await until('Android never entered deep idle', inDoze, seconds: 8);
            debugPrint(
              'Android DeviceIdleController and PowerManager report deep idle',
            );
            await traffic();
            expect(await inDoze(), isTrue);
            expect(await shell('pidof $package'), pid);
          } finally {
            try {
              final result = await watchdog.timeout(
                const Duration(seconds: 35),
              );
              expect(result.exitCode, 0);
            } finally {
              if (await shell('cmd deviceidle get force') == 'true') {
                await shell('cmd deviceidle unforce');
              }
              await until(
                'Android stayed idle',
                () async =>
                    await shell('cmd deviceidle get force') == 'false' &&
                    await shell('cmd deviceidle get deep') == 'ACTIVE' &&
                    (await shell(
                      'dumpsys power',
                    )).contains('mDeviceIdleMode=false'),
                seconds: 10,
              );
            }
          }
          expect(await shell('pidof $package'), pid);
          expect(await shell('cmd deviceidle get charging'), 'true');
          debugPrint('Android is active again with the same relay process');
        }

        await exercisePhoneRelay(
          stand,
          phone,
          seconds,
          status,
          () async {
            if (!freeze) {
              await shell('run-as $package touch files/finish');
              return;
            }
            // Signal only the disposable QA application from its own UID.
            final pid = await shell('pidof $package');
            expect(pid, matches(RegExp(r'^[1-9][0-9]*$')));
            try {
              await shell('run-as $package kill -STOP $pid');
              Future<void> checkStopped() async {
                expect(await shell('pidof $package'), pid);
                final state = await shell(
                  'run-as $package cat /proc/$pid/status',
                );
                expect(
                  state,
                  matches(RegExp(r'^State:\s+T\b', multiLine: true)),
                );
              }

              await checkStopped();
              await Future<void>.delayed(const Duration(seconds: 18));
              await checkStopped();
            } finally {
              if (await shell('pidof $package', optional: true) == pid) {
                await shell('run-as $package kill -CONT $pid');
              }
            }
          },
          background ? pause : null,
          env['XV_ANDROID_RELAY_DOZE'] == '1' ? idle : null,
          freeze,
          reuse
              ? (port) async {
                  await stop();
                  await shell('run-as $package rm files/finish files/result');
                  await start({
                    'host': phone,
                    'seconds': '$seconds',
                    'reuse': 'reopen',
                    'oldPort': '$port',
                  });
                }
              : null,
        );
        return;
      }
      final live = nostr && env['XV_ANDROID_RENEW'] == 'live';
      final renew = live || (nostr && env['XV_ANDROID_RENEW'] == '1');
      var mac = await stand.start(
        1,
        identityFixture: identity,
        mailboxPeriodSeconds: renew ? 9 * 86400 : null,
      );
      final command = {
        'peer': mac.invite.nodeId.hex,
        if (groups) 'groups': '1',
      };
      if (nostr) {
        final relay = cellular == null
            ? await AndroidNostrStand.start(address)
            : null;
        Map? initial;
        String? phonePid;
        if (renew && relay != null) {
          final old = mac;
          final oldPort = await relay.prepareDirect(old.port);
          final previous = BootstrapInvite(
            publicKey: old.invite.publicKey,
            nonce: old.invite.nonce,
            algo: old.invite.algo,
            transport: 'tcp://${address.address}:$oldPort',
          );
          await start({
            ...command,
            'wss': relay.url.toString(),
            'pem': relay.pem,
            'direct': previous.toUri(),
            'prime': live ? 'live' : '1',
            if (live) 'interrupt': '1',
          });
          initial = await status('primed');
          if (live) {
            phonePid = await shell('pidof $package');
            expect(phonePid, isNotEmpty);
          }
          await relay.cut();
          if (!live) await stop();
          await old.stop();
          mac = await stand.start(1);
          expect(old.invite.nodeId, mac.invite.nodeId);
          debugPrint(
            'Old certificate saved on Android. Reconnecting with the same Mac ID.',
          );
        }
        final int port;
        late Future<void> Function() cut;
        if (relay != null) {
          port = await relay.prepareDirect(mac.port);
          cut = relay.cut;
        } else {
          final gate = await StandGate.open(
            mac.port,
            bind: InternetAddress.loopbackIPv4,
          );
          final mapping = await Process.run('adb', [
            'reverse',
            'tcp:0',
            'tcp:${gate.port}',
          ]);
          expect(mapping.exitCode, 0);
          port = int.parse((mapping.stdout as String).trim());
          var removed = false;
          cut = () async {
            if (removed) return;
            gate.cut();
            final result = await Process.run('adb', [
              'reverse',
              '--remove',
              'tcp:$port',
            ]);
            expect(result.exitCode, 0);
            removed = true;
          };
          addTearDown(cut);
        }
        final invite = BootstrapInvite(
          publicKey: mac.invite.publicKey,
          nonce: mac.invite.nonce,
          algo: mac.invite.algo,
          transport: 'tcp://${address.address}:$port',
        );
        final setup = {
          ...command,
          'wss': cellular ?? relay!.url.toString(),
          if (relay != null) 'pem': relay.pem,
          if (cellular != null) 'cellular': '1',
        };
        if (live) {
          final uri = base64.encode(utf8.encode(invite.toUri()));
          await shell(
            'echo $uri | base64 -d | run-as $package tee files/next.tmp',
          );
          await shell('run-as $package mv files/next.tmp files/next');
        } else {
          await start({
            ...setup,
            'direct': invite.toUri(),
            'interrupt': '1',
            if (renew) 'renew': '1',
          });
        }
        final prepared = await status('prepared');
        if (live) expect(await shell('pidof $package'), phonePid);
        if (initial != null) {
          expect(prepared['id'], initial['id']);
          expect(prepared['code'], initial['code']);
          expect(prepared['renewed'], isTrue);
          debugPrint(
            'Android saved a new certificate without changing route labels.',
          );
        }
        final phone = NodeId.fromHex(prepared['id'] as String);
        final chat = await stand.chatWithId(mac.client, mac.path, phone);
        final events = NostrMailEvents.load(library: lib)!;
        final contacts = NostrChats(
          mac.invite.nodeId,
          chat.store,
          mac.client,
          chat.service,
          events,
          mac.handle,
        );
        addTearDown(contacts.close);
        expect(
          await contacts.save(phone, (
            code: prepared['code'] as String,
            urls: cellular ?? relay!.localUrl.toString(),
            alongsideRelays: false,
            groups: groups,
            endpoints: false,
          )),
          isTrue,
        );
        await until(
          'Mac checkpoint',
          () async => contacts.hasCheckpoint(phone),
          seconds: 75,
        );
        debugPrint('Both checkpoints prepared. Closing the direct path.');
        await cut();
        final queued = await status('open');
        final id = queued['message'] as String;
        if (relay != null) {
          await until(
            'no rejected Nostr deposit',
            () async => relay.refused > 0,
          );
        }
        expect(await chat.store.loadMessages(phone.hex), isEmpty);
        await stop();
        contacts.close();
        await chat.close();
        await mac.stop();

        final fresh = await stand.start(1, identityFixture: identity);
        expect(fresh.invite.nodeId, mac.invite.nodeId);
        final resumed = await stand.chatWithId(
          fresh.client,
          mac.path,
          phone,
          reopen: true,
        );
        final routes = NostrChats(
          fresh.invite.nodeId,
          resumed.store,
          fresh.client,
          resumed.service,
          events,
          fresh.handle,
        );
        addTearDown(routes.close);
        expect(await routes.ready, isTrue);
        expect(routes.hasCheckpoint(phone), isTrue);
        expect((await fresh.client.peers()).where((p) => p.isActive), isEmpty);
        if (relay != null) {
          expect(relay.accepted, isEmpty);
          relay.online = true;
        } else {
          expect(
            await shell('ip -4 route get 1.1.1.1'),
            contains(' dev rmnet'),
          );
          expect(await shell('settings get global wifi_on'), '0');
        }
        await start({...setup, 'message': id});
        debugPrint(
          'Both nodes restarted without peers. Waiting for Nostr delivery.',
        );
        if (cellular != null) {
          int? lastReport;
          final route = resumed.service.nostrRouteFor!(phone)!;
          progress = (state) {
            if (state['phase'] != 'waiting_nostr' ||
                state['seconds'] == lastReport) {
              return;
            }
            lastReport = state['seconds'] as int;
            debugPrint(
              'Nostr at ${lastReport}s phone allowed=${state['permitted']} '
              'checkpoint=${state['checkpoint']} response=${state['relayResponse']} '
              'deposit=${state['acceptedDeposit']} failure=${state['writeFailure']} '
              'polls=${state['polls']} verified=${state['verified']} '
              'timeouts=${state['timeouts']} errors=${state['errors']} '
              'receipt=${state['receipt']} reply=${state['reply']} '
              'Mac response=${route.recentlyResponded} deposit=${route.hasAcceptedDeposit} '
              'failure=${route.writeFailure?.name}',
            );
          };
        }
        final receiptBudget = cellular == null ? 125 : 245;
        await until('queued message missing on Mac', () async {
          final data = await shell(
            'run-as $package cat files/result',
            optional: true,
          );
          if (data.startsWith('{')) {
            final state = jsonDecode(data) as Map;
            if (state['phase'] == 'failed') fail(data);
            progress?.call(state);
          }
          return (await resumed.store.loadMessageById(phone.hex, id))?.body ==
              'Android offline';
        }, seconds: receiptBudget);
        debugPrint('Mac received the queued message. Sending reply.');
        await resumed.service.sendText(phone, 'Mac reply');
        final reply = (await resumed.store.loadMessages(
          phone.hex,
        )).singleWhere((m) => m.body == 'Mac reply');
        final received = await status('received');
        expect(received['reply'], reply.id);
        expect(received['before'], 'absent');
        expect(received['after'], 'nostr');
        await until(
          'Nostr receipt missing',
          () async =>
              (await resumed.store.loadMessageById(
                phone.hex,
                reply.id,
              ))?.status ==
              MessageStatus.delivered,
          seconds: receiptBudget,
        );
        expect((await fresh.client.peers()).where((p) => p.isActive), isEmpty);
        if (groups) {
          expect(routes.settings(phone)?.groups, isTrue);
          final owner = await stand.groups(
            1,
            fresh.invite.nodeId,
            fresh.client,
            resumed.store,
            resumed.service,
            identityFixture: identity,
          );
          final gid = await owner.createGroup('Phone Nostr');
          expect(
            await owner.addControlOp(
              gid,
              ControlOp.addMember,
              target: phone,
              role: GroupRole.member,
            ),
            isTrue,
          );
          expect(await owner.postMessage(gid, 'Mac group post'), isTrue);
          final remote = await status('group');
          expect(remote['group'], gid.hex);
          await until(
            'group outbox',
            () async => (await resumed.store.pendingOutboxFrames()).isEmpty,
            seconds: receiptBudget,
          );
          final posts = await owner.messagesOf(gid);
          expect(posts, hasLength(2));
          expect(
            posts.map((m) => m.ref),
            unorderedEquals([remote['post'], remote['answer']]),
          );
          expect(
            posts.singleWhere((m) => m.author == phone).body,
            'Android group reply',
          );
          expect(
            (await fresh.client.peers()).where((p) => p.isActive),
            isEmpty,
          );
          await stand.closeGroups(resumed.service, owner);
          debugPrint(
            'Nostr group histories match on Android and Mac, both queues empty.',
          );
        }
        relay?.checkTraffic();
        routes.close();
        await shell('run-as $package touch files/finish');
        final last = await status('passed');
        expect(last['id'], phone.hex);
        expect(last['message'], id);
        expect(last['reply'], reply.id);
        await resumed.close();
        final history = await stand.chatWithId(
          fresh.client,
          mac.path,
          phone,
          reopen: true,
        );
        expect(
          (await history.store.loadMessages(phone.hex)).map((m) => m.id),
          unorderedEquals([id, reply.id]),
        );
        await history.close();
        debugPrint(
          'Nostr only: both receipts and two unique IDs in each reopened store.',
        );
        return;
      }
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
      final regular = transition
          ? await stand.start(2, regularRelay: true)
          : null;
      final phoneGate = regular == null
          ? null
          : await StandGate.open(
              regular.port,
              bind: address,
              sourceHost: InternetAddress(env['XV_ANDROID_IP']!),
            );
      phoneGate?.cut();
      final pin = regular == null
          ? null
          : BootstrapPeerCfg(
              transport: 'tcp://[::1]:${regular.port}',
              publicKey: base64.encode(regular.invite.publicKey),
              nonce: base64.encode(regular.invite.nonce),
            );
      final stack = RealVeilStack.overParts(
        controller: StaticNodeController(
          const NodeStatus(phase: NodePhase.connected),
        ),
        transport: mac.client,
        myInvite: mac.invite,
        registeredSeeds: [?pin],
        joinEndpoint: mac.client.joinP2PEndpoint,
      );
      late final VolunteerRelay relay;
      final host = VolunteerSession(
        power: () async => true,
        regular: stack.onlineRegularRelay,
        join: stack.joinVolunteer,
        delay: Duration.zero,
        boot: (ip, permitted) async => relay = await VolunteerRelay.start(
          parent: parent,
          address: ip,
          port: port,
          seconds: 210,
          permitted: permitted,
          lib: lib,
        ),
      );
      addTearDown(() async {
        await host.stop();
        host.dispose();
      });
      await host.start(address, handover: transition);
      expect(host.phase, VolunteerPhase.running);
      final localGate = transition
          ? await StandGate.open(port, targetHost: address)
          : null;
      final localRoute = localGate == null
          ? relay.invite
          : BootstrapInvite(
              publicKey: relay.invite.publicKey,
              nonce: relay.invite.nonce,
              algo: relay.invite.algo,
              transport: 'tcp://[::1]:${localGate.port}',
            );
      await mac.client.joinInvite(localRoute.toUri());
      Future<bool> onlyRelay() async {
        final peers = (await mac.client.peers()).where((p) => p.isActive);
        return peers.length == 1 &&
            peers.single.nodeId == relay.invite.nodeId &&
            peers.single.relayCapable == true;
      }

      await until('Mac relay unavailable', onlyRelay);
      expect(await relay.reachableOffer(owner: mac.invite.nodeId), isNull);
      await start({
        ...command,
        'message': id,
        'relay': relay.invite.toUri(),
        if (regular != null)
          'regular': BootstrapInvite(
            publicKey: regular.invite.publicKey,
            nonce: regular.invite.nonce,
            algo: regular.invite.algo,
            transport: 'tcp://${address.address}:${phoneGate!.port}',
          ).toUri(),
      });
      final activePid = transition ? await shell('pidof $package') : null;
      if (transition) expect(activePid, matches(RegExp(r'^[1-9][0-9]*$')));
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
      final texts = {id: 'Android offline', reply.id: 'Mac reply'};
      if (regular != null) {
        expect(phoneGate!.refused, greaterThan(0));
        expect(await stack.redialSeeds(), 1);
        await until(
          'handover link unavailable',
          () async =>
              host.phase == VolunteerPhase.returning &&
              (await regular.client.peers()).any(
                (p) => p.isActive && p.nodeId == relay.invite.nodeId,
              ),
        );
        localGate!.cut();
        Future<bool> onlyRegular() async {
          final peers = (await mac.client.peers()).where((p) => p.isActive);
          return peers.length == 1 &&
              peers.single.nodeId == regular.invite.nodeId &&
              await stack.onlineRegularRelay() == pin;
        }

        await until('Mac still on volunteer', onlyRegular);
        debugPrint(
          'Mac on pinned relay, Android on volunteer. Sending over the bridge.',
        );
        await chat.service.sendText(phone, 'Across the relay bridge');
        final bridged = await status('bridged');
        final forward = bridged['bridge'] as String;
        final reverse = bridged['bridgeReply'] as String;
        await until(
          'missing bridge receipt',
          () async =>
              (await chat.store.loadMessageById(phone.hex, forward))?.status ==
              MessageStatus.delivered,
        );
        expect(
          (await chat.store.loadMessageById(phone.hex, reverse))?.body,
          'Android via volunteer',
        );
        texts[forward] = 'Across the relay bridge';
        texts[reverse] = 'Android via volunteer';
        expect(host.phase, VolunteerPhase.returning);
        expect(await onlyRegular(), isTrue);
        expect(phoneGate.links, isEmpty);
        final waiting = await status('waiting');
        await until(
          'volunteer did not release its lease',
          () async => host.phase == VolunteerPhase.restored,
        );
        final lateId = waiting['late'] as String;
        expect(await chat.store.loadMessageById(phone.hex, lateId), isNull);
        debugPrint(
          'Phone queued after volunteer shutdown. Restoring Wi-Fi path.',
        );
        phoneGate.resume();
        final recovered = await status('recovered');
        expect(recovered['late'], lateId);
        expect(await shell('pidof $package'), activePid);
        expect(await onlyRegular(), isTrue);
        expect(phoneGate.links, isNotEmpty);
        texts[lateId] = 'Android after volunteer shutdown';
        expect(texts, hasLength(5));
        debugPrint(
          'Android recovered automatically with the original queued ID.',
        );
      }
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
      final rows = await history.store.loadMessages(phone.hex);
      expect(rows.map((m) => m.id), unorderedEquals(texts.keys));
      for (final m in rows) {
        expect(m.body, texts[m.id]);
        if (m.direction == MessageDirection.outgoing) {
          expect(m.status, MessageStatus.delivered);
        }
      }
      await history.close();
      await host.stop();
      expect(await parent.list().isEmpty, isTrue);
    },
    skip:
        package == null ||
        lan == null ||
        path == null ||
        env['HIDDEN_VOLUME_FFI_DYLIB'] == null,
    timeout: Timeout(
      Duration(
        minutes: seconds > 0
            ? 65
            : env['XV_CELLULAR_WSS'] != null
            ? 25
            : 15,
      ),
    ),
  );
}

Future<void> exercisePhoneRelay(
  IsolatedChatStand stand,
  String phone,
  int seconds,
  Future<Map> Function(String) status,
  Future<void> Function() finish,
  Future<void> Function()? pause,
  Future<void> Function(Future<void> Function())? doze,
  bool freeze,
  Future<void> Function(int)? restart,
) async {
  final watch = Stopwatch()..start();
  final a = await stand.start(0);
  final b = await stand.start(1);
  final alice = a.invite.nodeId;
  final bob = b.invite.nodeId;
  final left = await stand.chat(a.client, a.path, b.invite);
  final right = await stand.chat(b.client, b.path, a.invite);
  const offline = 'Queued before the Android relay was available';
  await left.service.sendText(bob, offline);
  final pending = (await left.store.loadMessages(bob.hex)).single;
  expect(pending.status, isNot(MessageStatus.delivered));
  expect(await right.store.loadMessages(alice.hex), isEmpty);
  debugPrint('Waiting for Android volunteer provisioning');
  final ready = await status('serving');
  final invite = BootstrapInvite.parse(ready['invite'] as String);
  final endpoint = Uri.parse(invite.transport!);
  expect(endpoint.scheme, 'tcp');
  expect(endpoint.host, phone);
  expect(invite.nodeId, isNot(alice));
  expect(invite.nodeId, isNot(bob));
  debugPrint('Android volunteer ready after ${watch.elapsed.inSeconds}s');
  for (final node in [b, a]) {
    expect((await node.client.peers()).where((p) => p.isActive), isEmpty);
    await node.client.joinInvite(invite.toUri());
  }
  Future<bool> connected() async {
    for (final node in [a, b]) {
      final live = (await node.client.peers()).where((p) => p.isActive);
      if (live.length != 1 ||
          live.single.nodeId != invite.nodeId ||
          live.single.relayCapable != true) {
        return false;
      }
    }
    return true;
  }

  await until('Android relay not admitted', connected);
  await until(
    'offline message not acknowledged',
    () async =>
        (await left.store.loadMessageById(bob.hex, pending.id))?.status ==
        MessageStatus.delivered,
  );
  expect(
    (await right.store.loadMessageById(alice.hex, pending.id))?.body,
    offline,
  );
  await pause?.call();
  final sent = <String>{offline};
  if (restart != null) {
    expect(ready['reopened'], isFalse);
    await finish();
    expect((await status('passed'))['stop'], 'idle');
    await until(
      'first Android relay still connected',
      () async =>
          !(await a.client.peers()).any((p) => p.isActive) &&
          !(await b.client.peers()).any((p) => p.isActive),
    );
    const text = 'B queued during Android relay restart';
    sent.add(text);
    await right.service.sendText(alice, text);
    final queued = (await right.store.loadMessages(
      alice.hex,
    )).singleWhere((m) => m.body == text);
    expect(queued.status, isNot(MessageStatus.delivered));
    expect(await left.store.loadMessageById(bob.hex, queued.id), isNull);
    final elapsed = Stopwatch()..start();
    await restart(endpoint.port);
    final next = await status('serving').timeout(const Duration(seconds: 90));
    expect(next['reopened'], isTrue);
    final current = BootstrapInvite.parse(next['invite'] as String);
    expect(current.nodeId, invite.nodeId);
    final renewed = Uri.parse(current.transport!);
    expect(renewed.host, phone);
    expect(renewed.scheme, 'tcp');
    expect(renewed.port, isNot(endpoint.port));
    debugPrint(
      'Android saved ID matched. Starts ${ready['launchMs']}ms and ${next['launchMs']}ms, restart ${elapsed.elapsedMilliseconds}ms',
    );
    for (final node in [a, b]) {
      await node.client.joinInvite(current.toUri());
    }
    await until('reopened relay not admitted', connected);
    await until(
      'missing receipt after relay restart',
      () async =>
          (await right.store.loadMessageById(alice.hex, queued.id))?.status ==
          MessageStatus.delivered,
    );
    expect((await left.store.loadMessageById(bob.hex, queued.id))?.body, text);
  }
  final load = Stopwatch()..start();
  var nextReport = 0;
  while (load.elapsed.inSeconds < seconds) {
    final n = sent.length;
    final payload = '$n ${'x' * 1000}';
    sent.add('A $payload');
    sent.add('B $payload');
    await Future.wait([
      left.service.sendText(bob, 'A $payload'),
      right.service.sendText(alice, 'B $payload'),
    ]);
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(await connected(), isTrue);
    if (load.elapsed.inSeconds >= nextReport) {
      debugPrint(
        'Phone relay ${load.elapsed.inSeconds}s, ${sent.length} texts queued',
      );
      nextReport += 60;
    }
  }
  final idleIds = <String, String>{};
  if (doze != null) {
    await doze(() async {
      for (final (chat, peer, body) in [
        (left, bob, 'A during Android Doze'),
        (right, alice, 'B during Android Doze'),
      ]) {
        sent.add(body);
        await chat.service.sendText(peer, body);
        final row = (await chat.store.loadMessages(
          peer.hex,
        )).singleWhere((m) => m.body == body);
        idleIds[body] = row.id;
      }
      await Future<void>.delayed(const Duration(seconds: 15));
      for (final (chat, peer, body) in [
        (left, bob, 'A during Android Doze'),
        (right, alice, 'B during Android Doze'),
      ]) {
        final row = await chat.store.loadMessageById(peer.hex, idleIds[body]!);
        debugPrint('$body after 15s: ${row!.status.name}');
      }
    });
    await until('Relay did not recover after Doze', connected);
  }
  await until('Missing receipts through Android', () async {
    for (final (store, peer) in [(left.store, bob), (right.store, alice)]) {
      final rows = await store.loadMessages(peer.hex);
      if (rows.length < sent.length ||
          rows.any(
            (m) =>
                m.direction == MessageDirection.outgoing &&
                m.status != MessageStatus.delivered,
          )) {
        return false;
      }
    }
    return true;
  });
  expect(await connected(), isTrue);
  await finish();
  final stopped = await status('passed');
  expect(stopped['checks'], greaterThan(1));
  if (pause != null) {
    expect(stopped['stop'], 'power');
    expect(stopped['pausedChecks'], greaterThan(1));
    if (freeze) expect(stopped['longestGapMs'], greaterThanOrEqualTo(15000));
    debugPrint(
      'Android paused power checks: ${stopped['pausedChecks']}, '
      'longest gap ${stopped['longestGapMs']}ms, '
      '${freeze ? "process suspension" : "simulated unplug"} stopped relay',
    );
  }
  await until('Android sessions survived shutdown', () async {
    for (final node in [a, b]) {
      if ((await node.client.peers()).any((p) => p.isActive)) return false;
    }
    return true;
  });
  await left.close();
  await right.close();
  final ids = <String, String>{};
  for (final (node, peer) in [(a, b), (b, a)]) {
    final reopened = await stand.chat(
      node.client,
      node.path,
      peer.invite,
      reopen: true,
    );
    final rows = await reopened.store.loadMessages(peer.invite.nodeId.hex);
    expect(rows.length, sent.length);
    final seen = <String>{};
    for (final row in rows) {
      expect(sent.contains(row.body), isTrue);
      expect(seen.add(row.body), isTrue);
      expect(
        row.direction,
        (row.body == offline || row.body.startsWith('A ')) == (node == a)
            ? MessageDirection.outgoing
            : MessageDirection.incoming,
      );
      if (row.direction == MessageDirection.outgoing) {
        expect(row.status, MessageStatus.delivered);
      }
      if (node == a) {
        ids[row.body] = row.id;
      } else {
        expect(row.id, ids[row.body]);
      }
    }
    await reopened.close();
  }
  expect(ids.values.toSet().length, sent.length);
  expect(ids[offline], pending.id);
  for (final entry in idleIds.entries) {
    expect(ids[entry.key], entry.value);
  }
  debugPrint(
    'Phone relay confirmed ${sent.length} messages, ${stopped['checks']} power checks, port released',
  );
}
