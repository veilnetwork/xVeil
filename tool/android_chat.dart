// Debug-only entrypoint for the isolated ARM64 stand. No production profiles.
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/node/ratchet_ffi.dart';
import 'package:xveil/data/node/veil_library.dart';
import 'package:xveil/data/node/volunteer_relay.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/nostr_mail.dart';
import 'package:xveil/state/nostr_chat.dart';
import 'package:xveil/state/group_service.dart';
import 'package:xveil/state/group_epoch_service.dart';
import 'stand_tls.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/features/chat/chat_routes.dart';
import 'package:xveil/state/network_observation.dart';
import 'package:xveil/state/battery_power.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/volunteer_session.dart';

void require(bool ok, String reason) {
  if (!ok) throw StateError(reason);
}

class _Offline extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Stand offline before restart');
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kDebugMode || !Platform.isAndroid) return;
  final dir = (await getApplicationSupportDirectory()).path;
  require(
    RegExp(r'/network[.]veil[.]xveil[.]qa[.]p0[0-9]+/files$').hasMatch(dir),
    'QA package required',
  );
  final stage = ValueNotifier('Starting');
  runApp(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: ValueListenableBuilder(
            valueListenable: stage,
            builder: (_, text, _) =>
                Text('xVeil · Android P0\n$text', textAlign: TextAlign.center),
          ),
        ),
      ),
    ),
  );
  Future<void> report(Map<String, Object> status) async {
    final tmp = File('$dir/result.tmp');
    await tmp.writeAsString(jsonEncode(status), flush: true);
    await tmp.rename('$dir/result');
    stage.value = status['phase'].toString();
  }

  try {
    await report({'phase': 'starting'});
    final input = jsonDecode(await File('$dir/command').readAsString()) as Map;
    if (input['host'] != null) {
      await hostRelay(
        dir,
        InternetAddress(input['host'] as String),
        int.parse(input['seconds'] as String),
        input['background'] == '1',
        input['freeze'] == '1',
        input['reuse'] as String?,
        input['oldPort'] as String?,
        report,
      );
      return;
    }
    final peer = NodeId.fromHex(input['peer'] as String);
    final nostr = input['wss'] != null;
    final groups = nostr && input['groups'] == '1';
    final resume = input['message'] != null;
    final renew = input['renew'] == '1';
    final cellular = input['cellular'] == '1';
    if (cellular) {
      if (!resume) HttpOverrides.global = _Offline();
    } else if (nostr) {
      HttpOverrides.global = StandTrust(
        input['pem'] as String,
        Uri.parse(input['wss'] as String),
      );
    }
    final lib = verifiedVeilLibrary();
    final work = await Directory(dir).createTemp('ipc');
    final plan = localEndpointPlanFor('android', runtimeDir: work.path);
    final identity = cellular
        ? await File('$dir/identity').readAsString()
        : await rootBundle.loadString('assets/phone.toml');
    final settings = EmbeddedNode.composeConfig(
      identityToml: identity,
      listenTransport: 'quic://127.0.0.1:0',
      adminSocket: plan.adminEndpoint(work.path),
      ipcSocket: plan.ipcEndpoint(work.path),
      useBundledSeeds: false,
      meetingPoints: const [],
      lib: lib,
    );
    final node = EmbeddedNode.startDeferred(
      plan.adminEndpoint(work.path),
      lib: lib,
    );
    final store = HiddenVolumeStorage.async(workerSpaceOpener('$dir/phone.hv'));
    VeilFlutterTransport? transport;
    FfiRatchetStateHandle? handle;
    MessagingService? service;
    NostrChats? routes;
    GroupService? member;
    final result = <String, Object>{'externalPower': await hasVolunteerPower()};
    try {
      await node.applyConfigAsync(settings);
      final socket = plan.ipcSocket(work.path);
      final client = transport = await VeilFlutterTransport.connect(socket);
      handle = FfiRatchetStateHandle.connect(socket, lib: lib);
      final self = BootstrapInvite.parse(await client.createInvite());
      result['id'] = self.nodeId.hex;
      require(
        await store.open(
          password: 'android-stand-only',
          createIfMissing: !resume && !renew,
        ),
        'storage',
      );
      if (!resume && !renew) {
        await store.upsertContact(
          Contact(nodeId: peer, status: ContactStatus.accepted),
        );
      }
      final chat = service = MessagingService(client, store, anonymous: false)
        ..start();
      require(
        !(await client.peers()).any((p) => p.isActive),
        'unexpected route',
      );
      Future<ChatRoutes> observe() async {
        final network = NetworkObservation.decode(
          await const MethodChannel(
            'xveil/default_network',
          ).invokeMethod<Object?>('current'),
        );
        require(network.validated != null, 'missing system validation');
        final summary = ChatRoutes.inspect(
          contact: peer,
          network: network,
          peers: await client.mailboxPeers(),
          alongside: null,
          nostrLoaded: true,
          responded: false,
          cached: false,
        );
        require(
          summary.direct == DirectLink.absent && summary.nostr == NostrLink.off,
          'unexpected direct or Nostr path',
        );
        return summary;
      }

      final before = await observe();
      require(before.relay == RelayLink.absent, 'unexpected relay');
      result['internet'] = before.internet.name;
      result['before'] = before.relay.name;
      Future<void> waitFor(String reason, Future<bool> Function() ready) async {
        final elapsed = Stopwatch()..start();
        // LTE may lose multiple 30-second polls after a successful deposit.
        final budget = Duration(seconds: cellular && resume ? 240 : 120);
        while (elapsed.elapsed < budget) {
          if (await ready()) return;
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
        throw StateError(reason);
      }

      Future<bool> isolated() async =>
          !(await client.peers()).any((p) => p.isActive);
      if (nostr && !resume) {
        Future<String?> storedCert() async {
          final data = await store.loadFile(
            'nostr:peer.v1.${peer.hex}',
            maxBytes: 131072,
          );
          // Concurrent replacement can retire the chunks referenced by a
          // metadata read. Only count a complete replacement as a refresh.
          if (data == null) return null;
          final rows = jsonDecode(utf8.decode(data)) as List;
          require(rows.length == 3, 'one test device expected');
          return rows[2] as String;
        }

        final previous = renew ? await storedCert() : null;
        require(!renew || previous != null, 'missing initial certificate');
        await client.joinP2PEndpoint(input['direct'] as String);
        await waitFor(
          'direct preparation',
          () => client.mailboxPeerAdmitted(peer),
        );
        final config = NostrChats(
          self.nodeId,
          store,
          client,
          chat,
          NostrMailEvents.load(library: lib)!,
          handle,
        );
        routes = config;
        final String code;
        if (renew) {
          require(
            await config.ready && config.hasCheckpoint(peer),
            'restore original checkpoint',
          );
          code = config.settings(peer)!.code;
          await waitFor('refresh certificate', () async {
            final current = await storedCert();
            return current != null && current != previous;
          });
          result['renewed'] = true;
        } else {
          code = NostrChatCode.create(self.nodeId, peer);
          require(
            await config.save(peer, (
              code: code,
              urls: input['wss'] as String,
              alongsideRelays: false,
              groups: groups,
              endpoints: false,
            )),
            'route save',
          );
        }
        // Saving the route can finish before the first certificate refresh.
        // Keep the pairing link open for the normal NostrChats retry.
        await waitFor(
          'phone checkpoint',
          () async => config.hasCheckpoint(peer),
        );
        if (input['prime'] == 'live') {
          final original = await storedCert();
          require(original != null, 'initial certificate missing');
          await report({...result, 'phase': 'primed', 'code': code});
          await waitFor('first direct path still active', isolated);
          final next = File('$dir/next');
          await waitFor('new invitation missing', next.exists);
          await client.joinP2PEndpoint(await next.readAsString());
          await waitFor(
            'direct reconnect',
            () => client.mailboxPeerAdmitted(peer),
          );
          await waitFor('refresh live certificate', () async {
            final current = await storedCert();
            return current != null && current != original;
          });
          require(config.settings(peer)?.code == code, 'route changed');
          result['renewed'] = true;
        }
        if (input['prime'] == '1') {
          await report({...result, 'phase': 'primed', 'code': code});
          await Future<void>.delayed(const Duration(seconds: 90));
          throw StateError('Expected host restart');
        }
        await report({...result, 'phase': 'prepared', 'code': code});
        await waitFor('cut direct path', isolated);
        // Keep the configured route alive. The stand refuses writes until
        // after the process has been stopped and the Mac has restarted.
      }
      if (!resume) await chat.sendText(peer, 'Android offline');
      final pending = (await store.loadMessages(peer.hex)).single;
      require(
        pending.body == 'Android offline' &&
            pending.status != MessageStatus.delivered,
        'pending status',
      );
      result['message'] = pending.id;
      if (!resume && input['interrupt'] == '1') {
        // The host force-stops only this disposable QA package. Keep the
        // native node, messaging service and encrypted store live until then.
        await report({...result, 'phase': 'open'});
        await Future<void>.delayed(const Duration(seconds: 90));
        throw StateError('Host did not interrupt the test process');
      }
      if (resume) {
        require(pending.id == input['message'], 'message changed');
        final Future<bool> Function() validRoute;
        if (nostr) {
          final config = NostrChats(
            self.nodeId,
            store,
            client,
            chat,
            NostrMailEvents.load(library: lib)!,
            handle,
          );
          routes = config;
          require(
            await config.ready && config.hasCheckpoint(peer),
            'restore phone checkpoint',
          );
          require(
            config.settings(peer)?.urls == input['wss'],
            'restore WSS route',
          );
          validRoute = isolated;
          result['after'] = 'nostr';
        } else {
          final relay = parseVolunteer(input['relay'] as String)!;
          if (input['regular'] != null) {
            // Register once while the Wi-Fi path to the regular relay is down.
            final regular = BootstrapInvite.parse(input['regular'] as String);
            require(regular.nodeId != relay.nodeId, 'distinct relays');
            await client.joinInvite(regular.toUri());
          }
          await client.joinInvite(relay.toUri());
          validRoute = () async {
            final peers = (await client.peers()).where((p) => p.isActive);
            return peers.length == 1 &&
                peers.single.nodeId == relay.nodeId &&
                peers.single.relayCapable == true;
          };
          await waitFor('relay unavailable', validRoute);
          final after = await observe();
          require(after.relay == RelayLink.connected, 'relay state missing');
          result['after'] = after.relay.name;
          await chat.reconcileOnConnect();
        }
        final progress = Stopwatch()..start();
        var nextReport = 10;
        var polls = 0, events = 0, timeouts = 0, errors = 0;
        if (cellular) {
          chat.nostrRouteFor!(peer)!.onPollForTest =
              (verified, stalled, failed) {
                polls++;
                events += verified;
                timeouts += stalled;
                errors += failed;
              };
        }
        await waitFor('receipt or reply missing', () async {
          final rows = await store.loadMessages(peer.hex);
          if (cellular && progress.elapsed.inSeconds >= nextReport) {
            nextReport += 30;
            final route = chat.nostrRouteFor!(peer)!;
            await report({
              'phase': 'waiting_nostr',
              'seconds': progress.elapsed.inSeconds,
              'polls': polls,
              'verified': events,
              'timeouts': timeouts,
              'errors': errors,
              'permitted': await route.allowed(),
              'checkpoint': routes!.hasCheckpoint(peer),
              'relayResponse': route.recentlyResponded,
              'acceptedDeposit': route.hasAcceptedDeposit,
              'writeFailure': route.writeFailure?.name ?? 'none',
              'receipt': rows.any(
                (m) =>
                    m.id == pending.id && m.status == MessageStatus.delivered,
              ),
              'reply': rows.any((m) => m.body == 'Mac reply'),
            });
          }
          return rows.length == 2 &&
              rows.any(
                (m) =>
                    m.id == pending.id && m.status == MessageStatus.delivered,
              ) &&
              rows.any((m) => m.body == 'Mac reply');
        });
        if (!nostr) await chat.reconcileOnConnect();
        require(await validRoute(), 'route changed');
        final rows = await store.loadMessages(peer.hex);
        result['reply'] = rows.singleWhere((m) => m.body == 'Mac reply').id;
        if (groups) {
          require(routes!.settings(peer)?.groups == true, 'group opt-in lost');
          final group = member = GroupService(
            store,
            NativeGroupSigner(
              identityToml: identity,
              selfId: self.nodeId,
              selfPubKey: EmbeddedNode.signMessage(
                identity,
                Uint8List.fromList([1]),
                lib: lib,
              ).publicKey,
              lib: lib,
            ),
            epochService: GroupEpochService(client.mailboxCrypto()),
            send: (dst, gid, json) =>
                chat.sendGroupSnapshot(dst, gid.hex, json),
            sendRequiredSnapshot: (dst, gid, json) => chat.sendGroupSnapshot(
              dst,
              gid.hex,
              json,
              awaitInitialSend: false,
              requireEnqueue: true,
            ),
            sendSyncResponse: (dst, gid, json) => chat.sendGroupSnapshot(
              dst,
              gid.hex,
              json,
              awaitInitialSend: false,
            ),
          );
          chat.onGroupEntry = (sender, json) =>
              group.receiveGroupFrame(sender, json, fromStranger: false);
        }
        await report({...result, 'phase': 'received'});
        if (member != null) {
          final group = member;
          await waitFor('group snapshot missing', () async {
            final entries = await group.listGroups();
            if (entries.isEmpty) return false;
            final messages = await group.messagesOf(entries.single.groupId);
            return messages.isNotEmpty &&
                messages.single.author == peer &&
                messages.single.body == 'Mac group post';
          });
          final gid = (await group.listGroups()).single.groupId;
          require(await group.postMessage(gid, 'Android group reply'), 'post');
          await waitFor(
            'group queue',
            () async => (await store.pendingOutboxFrames()).isEmpty,
          );
          final messages = await group.messagesOf(gid);
          require(messages.length == 2 && await isolated(), 'group history');
          result['group'] = gid.hex;
          result['post'] = messages.singleWhere((m) => m.author == peer).ref;
          result['answer'] = messages
              .singleWhere((m) => m.author == self.nodeId)
              .ref;
          await report({...result, 'phase': 'group'});
        }
        if (input['regular'] != null) {
          final regular = BootstrapInvite.parse(input['regular'] as String);
          await waitFor(
            'missing bridge text',
            () async => (await store.loadMessages(
              peer.hex,
            )).any((m) => m.body == 'Across the relay bridge'),
          );
          require(await validRoute(), 'phone bypassed bridge');
          final bridgeText = (await store.loadMessages(
            peer.hex,
          )).singleWhere((m) => m.body == 'Across the relay bridge');
          result['bridge'] = bridgeText.id;
          await chat.sendText(peer, 'Android via volunteer');
          final reply = (await store.loadMessages(
            peer.hex,
          )).singleWhere((m) => m.body == 'Android via volunteer');
          result['bridgeReply'] = reply.id;
          await waitFor(
            'bridge reply not acknowledged',
            () async =>
                (await store.loadMessageById(peer.hex, reply.id))?.status ==
                MessageStatus.delivered,
          );
          require(await validRoute(), 'unexpected handover route');
          await report({...result, 'phase': 'bridged'});
          await waitFor('volunteer still online', isolated);
          await chat.sendText(peer, 'Android after volunteer shutdown');
          final queued = (await store.loadMessages(
            peer.hex,
          )).singleWhere((m) => m.body == 'Android after volunteer shutdown');
          require(
            queued.status != MessageStatus.delivered && await isolated(),
            'no outage',
          );
          result['late'] = queued.id;
          await report({...result, 'phase': 'waiting'});
          await waitFor('regular relay did not recover', () async {
            final live = (await client.peers()).where((p) => p.isActive);
            return live.length == 1 &&
                live.single.nodeId == regular.nodeId &&
                live.single.relayCapable == true;
          });
          await waitFor(
            'no receipt after handover',
            () async =>
                (await store.loadMessageById(peer.hex, queued.id))?.status ==
                MessageStatus.delivered,
          );
          require(
            (await observe()).relay == RelayLink.connected,
            'no restored relay',
          );
          await report({...result, 'phase': 'recovered'});
        }
        await waitFor(
          'host receipt timeout',
          () => File('$dir/finish').exists(),
        );
      }
    } finally {
      routes?.close();
      service?.onGroupEntry = null;
      await member?.dispose();
      await service?.dispose();
      await store.close();
      handle?.close();
      await transport?.dispose();
      require(
        await node.stopAsync(budget: const Duration(seconds: 30)),
        'stop',
      );
      await work.delete(recursive: true);
    }
    final history = HiddenVolumeStorage.async(
      workerSpaceOpener('$dir/phone.hv'),
    );
    require(
      await history.open(
        password: 'android-stand-only',
        createIfMissing: false,
      ),
      'reopen',
    );
    try {
      final rows = await history.loadMessages(peer.hex);
      final expected = {
        result['message'],
        if (resume) result['reply'],
        if (input['regular'] != null) ...[
          result['bridge'],
          result['bridgeReply'],
          result['late'],
        ],
      };
      if (input['regular'] != null) {
        require(
          rows.where((m) => m.direction == MessageDirection.outgoing).length ==
                  3 &&
              rows
                  .where((m) => m.direction == MessageDirection.outgoing)
                  .every((m) => m.status == MessageStatus.delivered),
          'reopened receipts',
        );
      }
      require(
        rows.length ==
                (input['regular'] != null
                    ? 5
                    : resume
                    ? 2
                    : 1) &&
            expected.length == rows.length &&
            rows.map((m) => m.id).toSet().containsAll(expected),
        'history',
      );
    } finally {
      await history.close();
    }
    await report({...result, 'phase': resume ? 'passed' : 'queued'});
  } catch (e, stack) {
    debugPrint('P0 stand failed: ${e.runtimeType}\n$stack');
    await report({
      'phase': 'failed',
      'type': e.runtimeType.toString(),
      'at': stack.toString().split('\n').take(3).join('\n'),
    });
  }
}

// The phone runs only the volunteer. A reusable relay has its own QA volume.
Future<void> hostRelay(
  String dir,
  InternetAddress address,
  int seconds,
  bool background,
  bool freeze,
  String? reuse,
  String? oldPort,
  Future<void> Function(Map<String, Object>) report,
) async {
  RangeError.checkValueInInterval(seconds, 30, 480);
  require(
    (await volunteerAddresses()).any((ip) => ip.address == address.address),
    'missing Wi-Fi interface',
  );
  final parent = await Directory.systemTemp.createTemp('p0-');
  var checks = 0;
  var pausedChecks = 0;
  var monitoring = false;
  var leftBackground = false;
  var simulateUnplug = false;
  final sinceSample = Stopwatch()..start();
  var longestGapMs = 0;
  bool paused() =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused;
  final lifecycle = AppLifecycleListener(
    onStateChange: (state) {
      if (monitoring && state != AppLifecycleState.paused) {
        leftBackground = true;
      }
    },
  );
  final reopening = reuse == 'reopen';
  final storage = reuse == null
      ? null
      : HiddenVolumeStorage.async(workerSpaceOpener('$dir/phone.hv'));
  if (storage != null) {
    require(
      await storage.open(
        password: 'android-stand-only',
        createIfMissing: !reopening,
      ),
      'relay profile',
    );
  }
  // The host-only QA app has no messaging transport. Use a fixed local
  // namespace for both processes, never as the relay key or address.
  final keys = storage == null
      ? null
      : VolunteerIdentities(storage, NodeId(Uint8List(32)..[0] = 17));
  var savedStarts = 0;
  Future<RelayLease> launch(InternetAddress ip, bool Function() allowed) async {
    final prepared = await keys?.forStart();
    if (prepared != null) savedStarts++;
    final socket = await ServerSocket.bind(ip, 0);
    final port = socket.port;
    await socket.close();
    require('$port' != oldPort, 'same relay port');
    return VolunteerRelay.start(
      parent: parent,
      address: ip,
      port: port,
      seconds: seconds + 210,
      permitted: allowed,
      prepared: prepared,
      lib: verifiedVeilLibrary(),
    );
  }

  final session = VolunteerSession(
    power: () async {
      final external = await hasVolunteerPower();
      if (simulateUnplug) return false;
      if (external) {
        checks++;
        if (monitoring && paused()) {
          pausedChecks++;
          final gap = sinceSample.elapsedMilliseconds;
          if (gap > longestGapMs) longestGapMs = gap;
        }
        sinceSample.reset();
      }
      return external;
    },
    regular: () async => null,
    join: (_) async => throw UnsupportedError('Relay only'),
    delay: Duration.zero,
    identities: keys,
    savedBoot: keys == null ? null : launch,
    boot: keys == null
        ? launch
        : (_, _) => throw StateError('unexpected cold boot'),
  );
  try {
    await report({'phase': 'preparing'});
    if (keys != null) {
      while (!session.canStart && !session.modeFailed) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      require(
        !session.modeFailed && session.reusable == reopening,
        'unexpected relay mode',
      );
      if (!reopening) await session.createReusable();
      require(session.reusable && session.invite == null, 'relay preparation');
    }
    final launchTime = Stopwatch()..start();
    await session.start(address);
    launchTime.stop();
    final invite = session.invite;
    if (invite == null) {
      await report({'phase': 'failed', 'reason': session.phase.name});
      return;
    }
    require(savedStarts == (keys == null ? 0 : 1), 'unexpected key source');
    await report({
      'phase': 'serving',
      'invite': invite.toUri(),
      'launchMs': launchTime.elapsedMilliseconds,
      'reopened': reopening,
    });
    final finish = File('$dir/finish');
    final requested = File('$dir/background');
    while (session.active && !await finish.exists()) {
      if (background &&
          !monitoring &&
          paused() &&
          await requested.exists() &&
          paused()) {
        monitoring = true;
        await report({'phase': 'paused'});
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    // The guard can reject a stale sample before the next power callback.
    if (freeze && sinceSample.elapsedMilliseconds > longestGapMs) {
      longestGapMs = sinceSample.elapsedMilliseconds;
    }
    if (!freeze) {
      require(session.phase == VolunteerPhase.running, 'lease interrupted');
    }
    if (background) {
      require(monitoring && pausedChecks > 1, 'no background power checks');
      // During a process freeze use real readings throughout. Neither mode
      // changes Android battery state or disconnects the ADB transport.
      if (!freeze) simulateUnplug = true;
      final elapsed = Stopwatch()..start();
      while ((session.active || session.phase == VolunteerPhase.stopping) &&
          elapsed.elapsed < const Duration(seconds: 25)) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      require(session.phase == VolunteerPhase.power, 'power shutdown failed');
      require(paused() && !leftBackground, 'app did not remain paused');
      if (freeze) {
        require(longestGapMs >= 15000, 'missing suspension gap');
        require(await hasVolunteerPower(), 'external power lost');
      }
    } else {
      await session.stop();
      require(session.phase == VolunteerPhase.idle, 'shutdown failed');
    }
    require(await parent.list().isEmpty, 'relay directory retained');
    final released = await ServerSocket.bind(
      address,
      Uri.parse(invite.transport!).port,
    );
    await released.close();
    await storage?.close();
    await report({
      'phase': 'passed',
      'checks': checks,
      'pausedChecks': pausedChecks,
      'longestGapMs': longestGapMs,
      'stop': session.phase.name,
    });
  } finally {
    lifecycle.dispose();
    await session.stop();
    session.dispose();
    if (storage?.isOpen == true) await storage!.close();
    if (await parent.list().isEmpty) await parent.delete();
  }
}
