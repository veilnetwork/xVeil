import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/crypto/blake3.dart';
import 'package:xveil/data/node/embedded_yggdrasil.dart';
import 'package:xveil/data/transport/veil_transport.dart' show NetworkAttachment;
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/node/yggdrasil_contacts.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/state/messaging_core.dart';
import 'package:xveil/state/group_service.dart' show NativeGroupSigner;
import 'package:xveil/state/yggdrasil_binding.dart';
import 'package:xveil/state/p2p_endpoint_service.dart';

import 'support/fake_setting_storage.dart';

Uint8List _pk(int fill) => Uint8List.fromList(List.filled(32, fill));

/// A peer id derived the way the wire derives it — `node_id == BLAKE3(pubkey)`
/// — so an invite minted from the same key really presents THIS peer.
NodeId _peer(int fill) => NodeId(blake3Hash(_pk(fill)));

/// A dialable bootstrap invite belonging to [fill]'s identity.
String _inviteUri(int fill, {String host = '192.168.1.9'}) => BootstrapInvite(
  publicKey: _pk(fill),
  nonce: Uint8List.fromList(List.filled(8, 3)),
  transport: 'tcp://$host:9000',
).toUri();

BootstrapInvite _identity() => BootstrapInvite(
  publicKey: Uint8List.fromList(List.filled(32, 7)),
  nonce: Uint8List.fromList(List.filled(8, 9)),
);

class _FakeMessaging implements MessagingService {
  final List<(NodeId, String)> sentEndpoints = [];
  final Map<String, NodeId> verifiedDevices = {};
  Future<bool> Function()? acceptEndpointShare;

  @override
  NodeId? identityOfDevice(NodeId device) => verifiedDevices[device.hex];

  bool revoked = false;
  @override
  bool deviceProofAllowed(NodeId identity, NodeId device) =>
      !revoked && verifiedDevices[device.hex] == identity;

  @override
  void Function(NodeId peer, String bodyJson)? onP2PEndpoints;
  @override
  void Function(NodeId device, String body)? onOwnDeviceEndpoints;
  @override
  Future<void> Function(NodeId device)? onOwnDeviceRevoked;
  @override
  Future<void> Function(NodeId peer)? onP2PPolicyChanged;

  @override
  Future<bool> sendP2PEndpoints(
    NodeId peer,
    String bodyJson, {
    required int sentAtMs,
  }) async {
    sentEndpoints.add((peer, bodyJson));
    return await acceptEndpointShare?.call() ?? true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// Native signature and delegation checks run in yggdrasil_binding_live_test.
class _Signer extends Fake implements NativeGroupSigner {
  @override
  NodeId get selfId => _identity().nodeId;
}

class _FixtureBinding extends Fake implements YggdrasilBinding {
  @override
  NativeGroupSigner get signer => _Signer();

  @override
  Map<String, String> sign(
    NodeId target,
    String device,
    int issued,
    List<String> offers,
    bool request,
  ) => {'fixture': 'valid'};
  @override
  bool accepts(
    Object? proof,
    NodeId author,
    NodeId localDevice,
    String device,
    int issued,
    List<String> offers,
    bool request,
    DateTime now,
  ) => proof is Map && proof['fixture'] == 'valid';
}

class _Harness {
  _Harness({
    this.allows = true,
    this.lanListen = true,
    this.ygg,
    this.mesh,
    this.cache,
    List<String>? addresses,
    this.listenTransports,
    this.listenScheme = 'tcp',
    this.injectPunch = false,
    this.punchResult = (connected: false, reason: 'hole punch timed out'),
    this.admitOnJoin = false,
    this.transportIdentity,
    this.nodeBoot,
  }) : addresses = addresses ?? ['192.168.1.70', '10.0.0.5'] {
    svc; // force the late-final service (attaches onP2PEndpoints)
  }

  final _FakeMessaging messaging = _FakeMessaging();
  final Object? nodeBoot;
  final BootstrapInvite? transportIdentity;
  final Set<String> registeredTransportPeers = {};
  bool allows;

  /// The per-contact messaging opt-in. Defaults to FALSE, matching the product
  /// default — a conversation gets no direct route unless someone asked for it.
  bool messagingAllows = false;
  void Function()? duringBinding;
  final YggdrasilListener? ygg;
  final EmbeddedYggdrasil? mesh;
  final YggdrasilContacts? cache;
  bool lanListen;
  List<String> addresses;
  List<String>? listenTransports;
  String listenScheme;
  bool admitted = false;

  /// Whether an [attemptHolePunch] adapter is wired (mirrors a stack that
  /// can / cannot punch).
  bool injectPunch;

  /// Canned outcome the injected punch adapter returns.
  P2PPunchResult punchResult;
  Future<P2PPunchResult> Function(Uint8List peer)? punchHandler;
  final Set<String> admittedDevices = {};

  /// When set, a successful `joinEndpoint` flips [admitted] — models the
  /// cheap host/LAN dial landing so the ladder never reaches the punch.
  bool admitOnJoin;

  /// Peers the injected punch adapter was invoked for (ladder-order proof).
  final List<Uint8List> punchCalls = [];
  final List<String> joined = [];
  Future<void> Function(String uri)? joinHandler;
  Future<bool> Function()? admissionHandler;
  DateTime now = DateTime.utc(2026, 7, 18, 12);
  Duration wallCorrection = Duration.zero;

  /// Contacts the boot-time announce should reach.
  List<NodeId> accepted = const [];

  /// My OWN other devices — not contacts, and never in [accepted].
  List<NodeId> ownDeviceTargets = const [];
  Object? acceptedError;

  Object? ownDevicesError;

  /// Devices of MY OWN identity document (hex) — the re-keying gate.
  final Set<String> ownDevices = {};

  /// The running node's TRANSPORT id (a sibling's differs from the identity).
  NodeId? selfNode;
  Future<bool> Function(NodeId)? ownDeviceHandler;

  /// Runs INSIDE the local-address mint — after `maybeShare` has taken the
  /// policy answer and before it sends. The seam exists so a test can put an
  /// identity switch exactly where a flag checked only on entry would miss it.
  void Function()? duringMint;
  Future<List<String>> Function()? addressHandler;

  /// How many times the local P2P policy was consulted. A disposed service
  /// asking at all is the defect: the closure it asks answers for whichever
  /// identity is active NOW, not the one whose pipeline it sends on.
  int policyReads = 0;

  /// How many times admission was asked. The route-staleness check sits on the
  /// path of every frame, so "how often does it cross the FFI" is part of what
  /// the tests have to pin — a check that asked per frame would be the probe
  /// cost this service is written to avoid.
  int admissionReads = 0;

  late final P2PEndpointService svc = P2PEndpointService(
    messaging,
    nodeBoot: nodeBoot,
    localAllowsP2P: (_) async {
      policyReads++;
      return allows;
    },
    messagingAllowsP2P: (_) async => messagingAllows,
    joinEndpoint: (uri) async {
      joined.add(uri);
      await joinHandler?.call(uri);
      registeredTransportPeers.add(BootstrapInvite.parse(uri).nodeId.hex);
      if (admitOnJoin) admitted = true;
    },
    pnetStatus: (peer) async {
      admissionReads++;
      return (
        admitted:
            await admissionHandler?.call() ??
            (admitted || admittedDevices.contains(NodeId(peer).hex)),
        hasCert: false,
      );
    },
    myIdentity: _identity,
    myTransportIdentity: transportIdentity == null
        ? null
        : () async => transportIdentity!,
    yggdrasilListener: ygg,
    embeddedYggdrasil: mesh,
    yggdrasilBinding: () async {
      duringBinding?.call();
      return _FixtureBinding();
    },
    yggdrasilContacts: cache,
    listenPort: () => 9000,
    listenScheme: () => listenScheme,
    lanListenEnabled: () => lanListen,
    localAddresses: () async {
      duringMint?.call();
      return await addressHandler?.call() ?? addresses;
    },
    listenTransports: listenTransports == null
        ? null
        : () async => listenTransports!,
    acceptedPeers: () async {
      final err = acceptedError;
      if (err != null) throw err;
      return accepted;
    },
    ownDevices: () async {
      final err = ownDevicesError;
      if (err != null) throw err;
      return ownDeviceTargets;
    },
    isOwnDevice: (p) async =>
        await ownDeviceHandler?.call(p) ?? ownDevices.contains(p.hex),
    selfNode: () async => selfNode ?? _identity().nodeId,
    attemptHolePunch: injectPunch
        ? (peer) async {
            punchCalls.add(peer);
            return punchHandler == null ? punchResult : await punchHandler!(peer);
          }
        : null,
    now: () => now.add(wallCorrection),
    elapsedNow: () => now,
  )..start();
}

class _RequestStore extends FakeSettingStorage {
  Contact? contact;
  @override
  Future<Contact?> getContact(NodeId peer) async => contact;
}

void main() {
  Future<YggdrasilListener?> listener({String Function()? address}) =>
      YggdrasilListener.discover(
        anonymous: false,
        lanListen: true,
        setting: () async => '1',
        port: 9000,
        addresses: () async => [address?.call() ?? '0201::1'],
        available: (_, _) async => true,
      );

  test(
    'returning uplink retries only the authorized mesh endpoint with messaging opt-in',
    () async {
      final root = await Directory.systemTemp.createTemp('mesh-return-');
      addTearDown(() => root.delete(recursive: true));
      final helper = File('${root.path}/helper');
      await helper.writeAsString(r'''#!/bin/sh
/bin/dd bs=1 count=34 of=/dev/null 2>/dev/null
printf "XVEIL4 %064d 201::1\n" 1
echo "UPLINK 1" >&2
/bin/dd bs=1 count=35 of=/dev/null 2>/dev/null
echo "DIAL 40000"
for i in 1 2 3 4 5 6 7 8 9; do
  /bin/dd bs=1 count=35 of=/dev/null 2>/dev/null
  echo "UPLINK 0" >&2
  echo "UPLINK 1" >&2
  echo "RETRY 0"
done
/bin/cat >/dev/null
''');
      expect(
        (await Process.run('/bin/chmod', ['700', helper.path])).exitCode,
        0,
      );
      final profile = FakeSettingStorage();
      await profile.putSetting(yggdrasilSetting, '1');
      final mesh = (await EmbeddedYggdrasil.start(
        profile: profile,
        anonymous: false,
        lanListen: true,
        executable: helper.path,
      ))!;
      addTearDown(mesh.close);
      mesh.bindDevice(_identity().nodeId);
      if (!mesh.listener.canAdvertise) {
        await mesh.connectivity
            .firstWhere((v) => v)
            .timeout(const Duration(seconds: 3));
      }
      final network = StreamController<NetworkAttachment>.broadcast(sync: true);
      addTearDown(network.close);
      mesh.watchNetwork(network.stream);
      final h = _Harness(ygg: mesh.listener, mesh: mesh, admitOnJoin: true);
      addTearDown(h.svc.dispose);
      final peer = _peer(1);
      final uri = _inviteUri(1, host: '[201::2]');
      h.admitted = true;
      h.messaging.onP2PEndpoints!(
        peer,
        jsonEncode({
          'v': 1,
          'ts': h.now.millisecondsSinceEpoch,
          'e': [_inviteUri(1), uri],
          'd': peer.hex,
          'y': {'fixture': 'valid'},
        }),
      );
      for (
        var n = 0;
        mesh.outboundRoutes.isEmpty || h.admissionReads == 0;
        n++
      ) {
        if (n >= 300) fail('No provisioned mesh dial');
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      h.admitted = false;
      final announced = h.messaging.sentEndpoints.length;
      var stalled = Completer<void>();
      h.joinHandler = (_) async {
        await stalled.future;
        throw StateError('previous network disappeared');
      };
      Future<void> reconnect() async {
        final up = mesh.connectivity.firstWhere((v) => v);
        network.add(NetworkAttachment.wifi);
        await up.timeout(const Duration(seconds: 3));
        await Future<void>.delayed(Duration.zero);
      }

      for (final (policy, consent, revokeDuringAdmission) in [
        (false, true, false),
        (true, false, false),
        (true, true, true),
        (true, true, false),
      ]) {
        h.allows = policy;
        h.messagingAllows = consent;
        h.admissionHandler = revokeDuringAdmission
            ? () async {
                h.messagingAllows = false;
                return false;
              }
            : null;
        await reconnect();
        if (revokeDuringAdmission) expect(h.messagingAllows, isFalse);
        expect(
          h.joined,
          policy && consent && !revokeDuringAdmission ? [uri] : isEmpty,
        );
        expect(h.messaging.sentEndpoints, hasLength(announced));
      }
      await reconnect();
      expect(h.joined, [uri]);
      h.messagingAllows = false;
      stalled.complete();
      await Future<void>.delayed(Duration.zero);
      expect(h.joined, [uri], reason: 'queued return must recheck consent');

      stalled = Completer<void>();
      h.messagingAllows = true;
      await reconnect();
      await reconnect();
      await reconnect();
      expect(h.joined, [uri, uri], reason: 'native joins must not overlap');
      h.joinHandler = null;
      stalled.complete();
      await Future<void>.delayed(Duration.zero);
      expect(h.joined, [uri, uri, uri], reason: 'coalesce two returns into one');
      expect(h.messaging.sentEndpoints, hasLength(announced));

      // The first admission poll after joining belongs to the old uplink.
      // A new return needs its own observation even at the same address.
      final polling = Completer<void>();
      final previous = Completer<bool>();
      h.admissionHandler = () {
        if (!polling.isCompleted) polling.complete();
        return previous.future;
      };
      await polling.future.timeout(const Duration(seconds: 2));
      h.admissionHandler = null;
      h.admitted = false;
      await reconnect();
      expect(h.joined, hasLength(4), reason: 'do not wait on a stale poll');
      previous.complete(true);
      await Future<void>.delayed(Duration.zero);
      expect(h.joined, hasLength(4));
    },
    skip: !EmbeddedYggdrasil.configured || !Platform.isMacOS,
  );

  test('device mailbox requires membership, matching device, target and signed mesh address', () async {
    final h = _Harness(ygg: await listener());
    addTearDown(h.svc.dispose);
    final peer = _peer(1);
    final mesh = _inviteUri(1, host: '[201::2]');
    final lan = _inviteUri(1, host: '10.0.0.2');
    final body = <String, Object>{
      'v': 1,
      'd': peer.hex,
      'ts': h.now.millisecondsSinceEpoch,
      'e': [mesh, lan],
      'y': {'fixture': 'valid', 'to': _identity().nodeId.hex},
    };
    Future<void> submit(Map<String, Object?> changes) async {
      h.messaging.onOwnDeviceEndpoints!(peer, jsonEncode({...body, ...changes}));
      await Future<void>.delayed(Duration.zero);
    }
    await submit({});
    expect(h.svc.knownEndpoints(peer), isEmpty);
    h.ownDevices.add(peer.hex);
    await submit({'d': _peer(2).hex});
    await submit({'e': [lan]});
    await submit({'y': null});
    await submit({'y': {'fixture': 'invalid', 'to': _identity().nodeId.hex}});
    await submit({'y': {'fixture': 'valid', 'to': _peer(3).hex}});
    expect(h.svc.knownEndpoints(peer), isEmpty);
    expect(h.joined, isEmpty);
    await submit({});
    expect(h.svc.knownEndpoints(peer), [mesh]);
    final membership = Completer<bool>();
    h.ownDeviceHandler = (_) => membership.future;
    await submit({'ts': h.now.millisecondsSinceEpoch + 1});
    await h.messaging.onOwnDeviceRevoked!(peer);
    membership.complete(true);
    await Future<void>.delayed(Duration.zero);
    expect(h.svc.knownEndpoints(peer), isEmpty);
  });

  test('silent recovery verifies request, permission and admission', () async {
    final store = _RequestStore();
    final cache = YggdrasilContacts(store);
    final peer = _peer(1);
    final uri = _inviteUri(1, host: '[201::2]');
    var ip = '201::1';
    final h = _Harness(ygg: await listener(address: () => ip), cache: cache);
    addTearDown(h.svc.dispose);
    store.contact = Contact(
      nodeId: peer,
      status: ContactStatus.pendingOutgoing,
      outgoingRequestId: 'original',
    );
    await store.putSetting(yggdrasilSetting, '1');
    await cache.rememberRequest(BootstrapInvite.parse(uri), 'original', h.now);
    Future<bool> restore([String id = 'original']) =>
        h.svc.restorePendingRequest(peer, id, () => true);
    expect(await restore(), isFalse);
    h.messagingAllows = true;
    expect(await restore('obsolete'), isFalse);
    ip = '201::3';
    expect(await restore(), isFalse);
    expect(h.joined, isEmpty);
    ip = '201::1';
    h.allows = false;
    expect(await restore(), isFalse);
    expect(h.joined, isEmpty);
    h.allows = true;
    expect(await restore(), isFalse);
    expect(h.joined, [uri]);
    h.joinHandler = (_) async {
      h.admitted = true;
      await store.putSetting(yggdrasilSetting, '0');
    };
    expect(await restore(), isFalse);
    await store.putSetting(yggdrasilSetting, '1');
    expect(await restore(), isTrue);
    expect(h.joined, [uri, uri]);
    expect(h.messaging.sentEndpoints, isEmpty);
  });

  test('an imported address is scoped to one pending request and opt-in', () async {
    final store = _RequestStore();
    final cache = YggdrasilContacts(store);
    final peer = _peer(1);
    final uri = _inviteUri(1, host: '[201::2]');
    final invite = BootstrapInvite.parse(uri);
    final now = DateTime.utc(2026, 7, 18, 12);
    final pending = Contact(nodeId: peer, status: ContactStatus.pendingOutgoing, outgoingRequestId: 'original');
    store.contact = pending;
    await cache.rememberRequest(invite, 'original', now);
    expect(await cache.pendingRequest(peer, now), isNull);
    await store.putSetting(yggdrasilSetting, '1');
    expect((await cache.pendingRequest(peer, now))?.toUri(), uri);
    expect(await cache.lookup(peer, now), isNull);
    expect(await cache.pendingRequest(peer, now.subtract(const Duration(seconds: 1))), isNull);
    expect(await cache.pendingRequest(peer, now.add(YggdrasilContacts.lifetime)), isNull);
    for (final contact in [
      null, Contact(nodeId: peer, status: ContactStatus.blocked),
      Contact(nodeId: peer), pending.copyWith(outgoingRequestId: 'replacement'),
    ]) {
      store.contact = contact;
      expect(await cache.pendingRequest(peer, now), isNull);
    }
    store.contact = pending;
    final h = _Harness(ygg: await listener(), cache: cache, admitOnJoin: true);
    addTearDown(h.svc.dispose);
    await h.svc.ensureReady(peer, budget: Duration.zero);
    await h.svc.warmForMessaging(peer);
    expect(h.joined, isEmpty);
    h.now = h.now.add(const Duration(minutes: 5));
    h.messagingAllows = true;
    await h.svc.warmForMessaging(peer);
    expect(h.joined, [uri]);
  });

  test(
    'messaging redials only a verified Yggdrasil contact after restart',
    () async {
      final store = FakeSettingStorage();
      final ygg = await listener();
      final peer = _peer(1);
      final invite = _inviteUri(1, host: '[201::2]');
      final h = _Harness(
        ygg: ygg,
        cache: YggdrasilContacts(store),
        admitOnJoin: true,
      );
      h.messaging.onP2PEndpoints!(
        peer,
        jsonEncode({
          'v': 1,
          'ts': h.now.millisecondsSinceEpoch,
          'e': [invite, _inviteUri(1)],
          'd': _peer(1).hex,
          'y': {'fixture': 'valid'},
        }),
      );
      await Future<void>.delayed(Duration.zero);
      h.svc.dispose();
      expect(store.settings.values.single, isNot(contains('192.168.')));
      final cache = YggdrasilContacts(store);
      expect(
        await cache.lookup(peer, h.now.add(const Duration(days: 8))),
        isNull,
      );
      final restarted = _Harness(ygg: ygg, cache: cache, admitOnJoin: true);
      await restarted.svc.warmForMessaging(peer);
      expect(restarted.joined, isEmpty);
      restarted.messagingAllows = true;
      restarted.now = restarted.now.add(const Duration(minutes: 5));
      await restarted.svc.warmForMessaging(peer);
      expect(restarted.joined, [invite]);
      restarted.svc.dispose();
    },
  );

  test('cached device requires a current identity binding', () async {
    final cache = YggdrasilContacts(FakeSettingStorage());
    final h = _Harness(ygg: await listener(), cache: cache, admitOnJoin: true);
    final peer = _peer(1);
    final device = _peer(2);
    final invite = _inviteUri(2, host: '[201::3]');
    await cache.remember(peer, device, [invite], h.now);
    await h.svc.ensureReady(peer, budget: Duration.zero);
    expect(h.joined, isEmpty);
    h.messaging.verifiedDevices[device.hex] = peer;
    h.messaging.revoked = true;
    await h.svc.ensureReady(peer, budget: Duration.zero);
    expect(h.joined, isEmpty);
    h.messaging.revoked = false;
    await h.svc.ensureReady(peer, budget: Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(h.joined, [invite]);
    h.svc.dispose();
  });

  test(
    'a delegated offer can dial its signed device without a native srcDevice',
    () async {
      final h = _Harness(ygg: await listener(), admitOnJoin: true);
      addTearDown(h.svc.dispose);
      final peer = _peer(1);
      final uri = _inviteUri(2, host: '[201::2]');
      h.messaging.onP2PEndpoints!(
        peer,
        jsonEncode({
          'v': 1,
          'ts': h.now.millisecondsSinceEpoch,
          'd': _peer(2).hex,
          'e': [uri],
          'y': {'fixture': 'valid'},
        }),
      );
      await Future<void>.delayed(Duration.zero);
      expect(h.joined, [uri]);
    },
  );

  test('an unsigned legacy frame keeps only its LAN candidate', () async {
    final h = _Harness(ygg: await listener(), admitOnJoin: true);
    addTearDown(h.svc.dispose);
    final peer = _peer(1);
    final uri = _inviteUri(1, host: '[201::2]');
    final lan = _inviteUri(1);
    final now = h.now.millisecondsSinceEpoch;
    final store = FakeSettingStorage();
    await store.putSetting('ygg.1.${peer.hex}', jsonEncode([now, uri]));
    expect(await YggdrasilContacts(store).lookup(peer, h.now), isNull);
    h.messaging.onP2PEndpoints!(
      peer,
      jsonEncode({
        'v': 1,
        'ts': now,
        'd': peer.hex,
        'e': [uri, lan],
      }),
    );
    await Future<void>.delayed(Duration.zero);
    expect(h.svc.knownEndpoints(peer), [lan]);
    expect(h.joined, [lan]);
  });

  test('unsigned Yggdrasil offers never reach the dialer or cache', () async {
    final store = FakeSettingStorage();
    final h = _Harness(ygg: await listener(), cache: YggdrasilContacts(store));
    addTearDown(h.svc.dispose);
    final peer = _peer(1);
    final uri = _inviteUri(1, host: '[201::2]');
    for (final proof in [
      null,
      {'fixture': 'invalid'},
    ]) {
      h.messaging.onP2PEndpoints!(
        peer,
        jsonEncode({
          'v': 1,
          'ts': h.now.millisecondsSinceEpoch,
          'd': peer.hex,
          'e': [uri],
          'y': ?proof,
        }),
      );
      await Future<void>.delayed(Duration.zero);
      expect(h.svc.knownEndpoints(peer), isEmpty);
      expect(h.joined, isEmpty);
      expect(store.settings, isEmpty);
    }
  });

  test('revocation during verification prevents a system mesh dial and reshare', () async {
    final system = (await listener())!;
    final h = _Harness(ygg: system, addresses: [], admitOnJoin: true);
    addTearDown(h.svc.dispose);
    final peer = _peer(1);
    h.duringBinding = system.revoke;
    h.messaging.onP2PEndpoints!(
      peer,
      jsonEncode({
        'v': 1,
        'ts': h.now.millisecondsSinceEpoch,
        'e': [_inviteUri(1, host: '[201::2]')],
        'd': peer.hex,
        'y': {'fixture': 'valid'},
      }),
    );
    await Future<void>.delayed(Duration.zero);
    expect(system.canAdvertise, isFalse);
    expect(h.svc.knownEndpoints(peer), isEmpty);
    expect(h.joined, isEmpty);
    await h.svc.maybeShare(peer, force: true);
    expect(h.messaging.sentEndpoints, isEmpty);
  });

  test('system address changes suppress only the old mesh offer', () async {
    var ip = '201::1';
    final system = await listener(address: () => ip);
    final h = _Harness(ygg: system!, addresses: ['10.0.0.1']);
    addTearDown(h.svc.dispose);
    final peer = _peer(1);
    h.duringBinding = () => ip = '201::2';
    await h.svc.maybeShare(peer, force: true);
    final frame = jsonDecode(h.messaging.sentEndpoints.single.$2) as Map;
    expect(frame.containsKey('y'), isFalse);
    final uri = (frame['e'] as List).single as String;
    expect(BootstrapInvite.parse(uri).transport, 'tcp://10.0.0.1:9000');
    h.duringBinding = null;
    ip = '0201::1';
    await h.svc.maybeShare(peer, force: true);
    final restored = jsonDecode(h.messaging.sentEndpoints.last.$2) as Map;
    expect(restored.containsKey('y'), isTrue);
    expect(restored['e'], hasLength(2));
  });

  test('a lost mesh link during signing keeps only the LAN offer', () async {
    var connected = true;
    final h = _Harness(
      ygg: YggdrasilListener.embedded('201::1', 12345, () => connected),
      addresses: ['10.0.0.1'],
    );
    addTearDown(h.svc.dispose);
    h.duringBinding = () => connected = false;
    await h.svc.maybeShare(_peer(1));
    expect(connected, isFalse);
    final frame = jsonDecode(h.messaging.sentEndpoints.single.$2) as Map;
    expect(frame.containsKey('y'), isFalse);
    final uri = (frame['e'] as List).single as String;
    expect(BootstrapInvite.parse(uri).transport, 'tcp://10.0.0.1:9000');
    h.addresses = [];
    await h.svc.maybeShare(_peer(1), force: true);
    expect(h.messaging.sentEndpoints, hasLength(1));
  });

  test('Yggdrasil reserves a slot alongside QUIC LAN and srflx', () async {
    final h = _Harness(
      ygg: await listener(),
      addresses: ['10.0.0.1', '10.0.0.2', '10.0.0.3', '10.0.0.4'],
      listenScheme: 'quic',
      listenTransports: ['srflx://203.0.113.42:9001'],
    );
    await h.svc.maybeShare(_peer(1));
    final body = jsonDecode(h.messaging.sentEndpoints.single.$2) as Map;
    expect(
      (body['e'] as List).map(
        (u) => BootstrapInvite.parse(u as String).transport,
      ),
      [
        'quic://10.0.0.1:9000',
        'quic://10.0.0.2:9000',
        'tcp://[201::1]:9000',
        'quic://203.0.113.42:9000',
      ],
    );
    h.svc.dispose();
  });

  test(
    'Yggdrasil join rechecks permission after a pending admission read',
    () async {
      final h = _Harness(ygg: await listener(), admitOnJoin: true);
      addTearDown(h.svc.dispose);
      final pending = Completer<bool>();
      h.admissionHandler = () => pending.future;
      final peer = _peer(1);
      final uri = _inviteUri(1, host: '[201::2]');
      h.messaging.onP2PEndpoints!(peer, jsonEncode({
        'v': 1,
        'ts': h.now.millisecondsSinceEpoch,
        'e': [uri],
        'd': peer.hex,
        'y': {'fixture': 'valid'},
      }));
      await Future<void>.delayed(Duration.zero);
      expect(h.admissionReads, greaterThan(0));
      h.allows = false;
      pending.complete(false);
      await Future<void>.delayed(Duration.zero);
      expect(h.joined, isEmpty);
    },
  );

  test(
    'Yggdrasil dial requires opt-in, permission and the contact key',
    () async {
      final ygg = await listener();
      final invite = _inviteUri(1, host: '[201::2]');
      for (final on in [false, true]) {
        for (final allows in [false, true]) {
          final h = _Harness(
            ygg: on ? ygg : null,
            allows: allows,
            admitOnJoin: true,
          );
          h.messaging.onP2PEndpoints!(
            _peer(1),
            jsonEncode({
              'v': 1,
              'ts': h.now.millisecondsSinceEpoch,
              'e': [_inviteUri(2, host: '[201::3]'), invite],
              'd': _peer(1).hex,
              'y': {'fixture': 'valid'},
            }),
          );
          await Future<void>.delayed(Duration.zero);
          expect(h.joined, on && allows ? [invite] : isEmpty);
          h.svc.dispose();
        }
      }
    },
  );

  test('a late direct result cannot restore a retired device', () {
    fakeAsync((time) {
      final h = _Harness(injectPunch: true);
      final device = _peer(0x72);
      h.ownDevices.add(device.hex);
      final gate = Completer<P2PPunchResult>();
      h.punchHandler = (_) => gate.future;
      bool? ready;
      unawaited(
        h.svc
            .ensureReady(device, budget: Duration.zero)
            .then((v) => ready = v),
      );
      time.flushMicrotasks();
      expect(h.punchCalls.map(NodeId.new), [device]);
      h.ownDevices.remove(device.hex);
      unawaited(h.messaging.onOwnDeviceRevoked!(device));
      gate.complete((connected: true, reason: 'fixture direct'));
      time.flushMicrotasks();
      expect(ready, isFalse);
      expect(h.svc.routeFor(device), isNull);
      h.svc.dispose();
    });
  });

  test('a parked first punch does not delay a reachable second device', () {
    fakeAsync((time) {
      final h = _Harness(injectPunch: true);
      final identity = _peer(0x71), first = _peer(0x72), second = _peer(0x73);
      final gate = Completer<P2PPunchResult>();
      h.punchHandler = (target) async {
        if (NodeId(target) == first) return gate.future;
        h.admittedDevices.add(second.hex);
        return (connected: true, reason: 'fixture direct');
      };
      for (final entry in [(first, 7), (second, 8)]) {
        h.messaging.onP2PEndpoints!(
          identity,
          jsonEncode({
            'v': 1,
            'ts': entry.$2,
            'd': entry.$1.hex,
            'e': [_inviteUri(0x71)],
          }),
        );
        time.flushMicrotasks();
      }
      bool? ready;
      unawaited(
        h.svc
            .ensureReady(identity, budget: Duration.zero)
            .then((v) => ready = v),
      );
      time.elapse(const Duration(seconds: 5));
      expect(ready, isTrue);
      expect(h.punchCalls.map(NodeId.new), [first, second]);
      expect(gate.isCompleted, isFalse);
      gate.complete((connected: false, reason: 'fixture timeout'));
      time.flushMicrotasks();
      h.svc.dispose();
    });
  });
  test('a parked admission read retires after native deadline', () {
    fakeAsync((time) {
      final h = _Harness();
      final gate = Completer<bool>();
      h.admissionHandler = () => gate.future;
      bool? first, later;
      unawaited(
        h.svc
            .ensureReady(_peer(8), budget: Duration.zero)
            .then((v) => first = v),
      );
      time.elapse(const Duration(seconds: 1));
      expect(first, isFalse);
      h.admissionHandler = () async => true;
      time.elapse(const Duration(minutes: 5));
      unawaited(
        h.svc
            .ensureReady(_peer(8), budget: Duration.zero)
            .then((v) => later = v),
      );
      time.elapse(const Duration(seconds: 1));
      expect(later, isTrue);
      expect(h.admissionReads, 2);
      gate.complete(false);
      time.flushMicrotasks();
      h.svc.dispose();
    });
  });
  test('parked sibling lookup does not permanently hold updated address', () {
    fakeAsync((time) {
      final h = _Harness(admitOnJoin: true);
      final gate = Completer<bool>();
      var calls = 0;
      h.ownDeviceHandler = (_) {
        return ++calls == 2 ? gate.future : Future.value(false);
      };
      final peer = _peer(4);
      final first = _inviteUri(4, host: '192.0.2.1');
      final second = _inviteUri(4, host: '192.0.2.2');
      h.messaging.onP2PEndpoints!(
        peer,
        jsonEncode({
          'v': 1,
          'ts': 1,
          'e': [first],
        }),
      );
      time.flushMicrotasks();
      expect(calls, greaterThanOrEqualTo(2));
      h.messaging.onP2PEndpoints!(
        peer,
        jsonEncode({
          'v': 1,
          'ts': 2,
          'e': [second],
        }),
      );
      time.elapse(const Duration(minutes: 5));
      expect(h.svc.knownEndpoints(peer), [second]);
      expect(h.joined, [second]);
      expect(gate.isCompleted, isFalse);
      gate.complete(false);
      time.flushMicrotasks();
      expect(h.joined, [second]);
      h.svc.dispose();
    });
  });
  test('overlapping readiness checks share a pending punch', () {
    fakeAsync((time) {
      final h = _Harness(injectPunch: true);
      final gate = Completer<P2PPunchResult>();
      h.punchHandler = (_) => gate.future;
      final peer = _peer(4);
      unawaited(h.svc.ensureReady(peer, budget: Duration.zero));
      time.flushMicrotasks();
      expect(h.punchCalls, hasLength(1));
      unawaited(h.svc.ensureReady(peer, budget: Duration.zero));
      time.flushMicrotasks();
      expect(h.punchCalls, hasLength(1));
      gate.complete((connected: false, reason: 'fixture'));
      time.flushMicrotasks();
      h.svc.dispose();
    });
  });

  test('automatic share remains coalesced until its send settles', () async {
    final boot = Object();
    final peer = _peer(8);
    final first = _Harness(nodeBoot: boot)..accepted = [peer];
    final second = _Harness(nodeBoot: boot)..accepted = [peer];
    addTearDown(first.svc.dispose);
    addTearDown(second.svc.dispose);
    final gate = Completer<bool>();
    final entered = Completer<void>();
    first.messaging.acceptEndpointShare = () async {
      entered.complete();
      return gate.future;
    };
    final announcing = first.svc.announceLocalEndpoints();
    try {
      await entered.future.timeout(const Duration(seconds: 2));
      second.now = first.now.add(const Duration(seconds: 3));
      final replacing = second.svc.announceLocalEndpoints();
      await pumpEventQueue();
      expect(first.messaging.sentEndpoints, hasLength(1));
      expect(second.messaging.sentEndpoints, isEmpty);
      expect(gate.isCompleted, isFalse);
      gate.complete(true);
      await replacing;
      expect(second.messaging.sentEndpoints, isEmpty);
    } finally {
      if (!gate.isCompleted) gate.complete(true);
      await announcing;
    }
  });
  test('startup shares one listener snapshot across contacts', () async {
    final h = _Harness(listenTransports: ['srflx://203.0.113.42:61812'])
      ..accepted = List.generate(32, (i) => _peer(i + 10));
    addTearDown(h.svc.dispose);
    var mints = 0;
    h.duringMint = () => mints++;
    await h.svc.announceLocalEndpoints();
    expect(h.messaging.sentEndpoints, hasLength(32));
    expect(mints, 1);
    final stamps = h.messaging.sentEndpoints
        .map((frame) => (jsonDecode(frame.$2) as Map)['ts'] as int)
        .toSet();
    expect(stamps, hasLength(1));
    await h.svc.maybeShare(_peer(10), force: true);
    final newer = (jsonDecode(h.messaging.sentEndpoints.last.$2) as Map)['ts'];
    expect(newer, greaterThan(stamps.single));
  });
  test('reachable public candidate beats unrelated private networks', () async {
    final h = _Harness(injectPunch: true);
    addTearDown(h.svc.dispose);
    final peer = _peer(9);
    final uris = [
      _inviteUri(9, host: '192.168.21.1'),
      _inviteUri(9, host: '192.168.22.1'),
      _inviteUri(9, host: '10.19.1.1'),
      _inviteUri(9, host: '203.0.113.49'),
    ];
    h.joinHandler = (uri) async {
      if (uri == uris.last) h.admitted = true;
    };
    h.messaging.onP2PEndpoints!(peer, jsonEncode({'v': 1, 'ts': 1, 'e': uris}));
    await pumpEventQueue();
    expect(h.joined, [uris.last]);
    expect(await h.svc.ensureReady(peer), isTrue);
    expect(h.punchCalls, isEmpty);
    expect(h.admitted, isTrue);
  });
  test('same-LAN candidate beats virtual adapters without a public address',
      () async {
    final h = _Harness(addresses: ['192.168.1.54', '10.9.5.82']);
    addTearDown(h.svc.dispose);
    final peer = _peer(9);
    final uris = [
      _inviteUri(9, host: '172.27.64.1'),
      _inviteUri(9, host: '192.168.1.46'),
      _inviteUri(9, host: '172.27.16.1'),
    ];
    h.joinHandler = (uri) async {
      if (uri == uris[1]) h.admitted = true;
    };
    h.messaging.onP2PEndpoints!(peer, jsonEncode({'v': 1, 'ts': 1, 'e': uris}));
    await pumpEventQueue();
    expect(h.joined, [uris[1]]);
    expect(await h.svc.ensureReady(peer), isTrue);
  });
  test('contact list failure preserves own-device announcements', () async {
    final h = _Harness()
      ..acceptedError = StateError('contact read unavailable')
      ..ownDeviceTargets = [_peer(92)];
    addTearDown(h.svc.dispose);
    await h.svc.announceLocalEndpoints();
    expect(h.messaging.sentEndpoints.map((e) => e.$1), [_peer(92)]);
  });
  test('own devices retain startup priority', () async {
    final h = _Harness()
      ..accepted = List.generate(32, (i) => _peer(i + 10))
      ..ownDeviceTargets = [_peer(92)];
    addTearDown(h.svc.dispose);
    await h.svc.announceLocalEndpoints();
    expect(h.messaging.sentEndpoints, hasLength(32));
    expect(h.messaging.sentEndpoints.any((e) => e.$1 == _peer(92)), isTrue);
  });
  test('delayed LAN list does not discard available public address', () {
    fakeAsync((time) {
      final h = _Harness(listenTransports: ['srflx://203.0.113.42:61812']);
      final gate = Completer<List<String>>();
      h.addressHandler = () => gate.future;
      var done = false;
      unawaited(h.svc.maybeShare(_peer(7)).then((_) => done = true));
      time.elapse(const Duration(seconds: 4));
      expect(done, isTrue);
      expect(h.messaging.sentEndpoints, hasLength(1));
      expect(h.messaging.sentEndpoints.single.$2, contains('203.0.113.42'));
      gate.complete([]);
      time.flushMicrotasks();
      expect(h.messaging.sentEndpoints, hasLength(1));
      h.svc.dispose();
    });
  });
  test('expired admission wait retains one native read', () {
    fakeAsync((time) {
      final h = _Harness();
      final gate = Completer<bool>();
      h.admissionHandler = () => gate.future;
      var completed = 0;
      for (var i = 0; i < 4; i++) {
        unawaited(
          h.svc
              .ensureReady(_peer(8), budget: Duration.zero)
              .then((_) => completed++),
        );
        time.elapse(const Duration(milliseconds: 800));
      }
      expect(completed, 4);
      expect(gate.isCompleted, isFalse);
      expect(h.admissionReads, 1);
      gate.complete(false);
      time.flushMicrotasks();
      h.svc.dispose();
    });
  });

  test('public candidate retains a slot among four LAN addresses', () async {
    final h = _Harness(
      addresses: ['192.168.1.70', '10.0.0.5', '172.16.0.8', '192.168.8.12'],
      listenTransports: ['srflx://203.0.113.42:61812'],
    );
    addTearDown(h.svc.dispose);
    await h.svc.maybeShare(_peer(1));
    final body = jsonDecode(h.messaging.sentEndpoints.single.$2) as Map;
    final uris = (body['e'] as List).cast<String>();
    expect(uris, hasLength(4));
    expect(uris.any((uri) => uri.contains('203.0.113.42')), isTrue);
  });

  test('refused endpoint announcement can be retried', () async {
    final h = _Harness();
    addTearDown(h.svc.dispose);
    final peer = _peer(1);
    h.messaging.acceptEndpointShare = () async => false;
    await h.svc.maybeShare(peer);
    expect(h.messaging.sentEndpoints, hasLength(1));
    h.messaging.acceptEndpointShare = () async => true;
    h.now = h.now.add(const Duration(seconds: 30));
    await h.svc.maybeShare(peer);
    expect(h.messaging.sentEndpoints, hasLength(2));
    await h.svc.maybeShare(peer);
    expect(h.messaging.sentEndpoints, hasLength(2));
    h.now = h.now.add(const Duration(minutes: 3));
    await h.svc.maybeShare(peer);
    expect(h.messaging.sentEndpoints, hasLength(3));
  });

  test('clock stand: endpoint sharing preserves throttle and wire dates', () async {
    final h = _Harness();
    addTearDown(h.svc.dispose);
    final peer = _peer(1);
    await h.svc.maybeShare(peer);
    final first = jsonDecode(h.messaging.sentEndpoints.single.$2) as Map;
    expect(first['ts'], h.now.millisecondsSinceEpoch);
    h.wallCorrection = const Duration(days: 3650);
    await h.svc.maybeShare(peer);
    expect(h.messaging.sentEndpoints, hasLength(1));
    h.now = h.now.add(const Duration(minutes: 3));
    await h.svc.maybeShare(peer);
    expect(h.messaging.sentEndpoints, hasLength(2));
    final second = jsonDecode(h.messaging.sentEndpoints.last.$2) as Map;
    expect(second['ts'], h.now.add(h.wallCorrection).millisecondsSinceEpoch);
    h.wallCorrection = const Duration(days: -3650);
    await h.svc.maybeShare(peer);
    expect(h.messaging.sentEndpoints, hasLength(2));
    h.now = h.now.add(const Duration(minutes: 3));
    await h.svc.maybeShare(peer);
    expect(h.messaging.sentEndpoints, hasLength(3));
    final third = jsonDecode(h.messaging.sentEndpoints.last.$2) as Map;
    // Existing monotonic sender revision stays intact; local pacing does not
    // rewrite or reinterpret protocol timestamps.
    expect(third['ts'], greaterThan(second['ts'] as int));
  });

  test('enabling direct messaging retries a previously denied warm', () async {
    final h = _Harness(injectPunch: true)..messagingAllows = false;
    addTearDown(h.svc.dispose);
    final peer = _peer(1);
    await h.svc.warmForMessaging(peer);
    expect(h.messaging.sentEndpoints, isEmpty);
    h.messagingAllows = true;
    h.now = h.now.add(const Duration(seconds: 30));
    final warming = h.svc.warmForMessaging(peer);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(h.messaging.sentEndpoints, hasLength(1));
    h.admitted = true;
    await warming.timeout(const Duration(seconds: 3));
  });

  test('slow endpoint share does not hold back another contact', () async {
    final peers = List.generate(6, (i) => _peer(i + 1));
    final h = _Harness()..accepted = peers;
    addTearDown(h.svc.dispose);
    final gate = Completer<bool>();
    final entered = Completer<void>();
    var sends = 0;
    h.messaging.acceptEndpointShare = () async {
      if (++sends != 1) return true;
      entered.complete();
      return gate.future;
    };
    final announcing = h.svc.announceLocalEndpoints();
    try {
      await entered.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(
        h.messaging.sentEndpoints.map((e) => e.$1),
        unorderedEquals(peers),
      );
      gate.complete(true);
      await announcing.timeout(const Duration(seconds: 2));
      expect(
        h.messaging.sentEndpoints.map((e) => e.$1),
        unorderedEquals(peers),
      );
    } finally {
      if (!gate.isCompleted) gate.complete(false);
      await announcing;
    }
  });

  test('direct punch can succeed while endpoint send is pending', () async {
    final h = _Harness(
      injectPunch: true,
      punchResult: (connected: true, reason: 'ok'),
    );
    addTearDown(h.svc.dispose);
    final gate = Completer<bool>();
    final entered = Completer<void>();
    h.messaging.acceptEndpointShare = () async {
      if (!entered.isCompleted) entered.complete();
      return gate.future;
    };
    final ready = h.svc.ensureReady(
      _peer(5),
      budget: const Duration(milliseconds: 10),
    );
    try {
      await entered.future.timeout(const Duration(seconds: 2));
      expect(await ready.timeout(const Duration(seconds: 2)), isTrue);
      expect(h.punchCalls, hasLength(1));
      expect(gate.isCompleted, isFalse);
    } finally {
      if (!gate.isCompleted) gate.complete(false);
      await ready;
    }
  });

  test(
    'pending admission query does not hold the direct dial indefinitely',
    () async {
      final h = _Harness(admitOnJoin: true);
      addTearDown(h.svc.dispose);
      final gate = Completer<bool>();
      h.admissionHandler = () => gate.future;
      final peer = _peer(7);
      final uri = _inviteUri(7);
      h.messaging.onP2PEndpoints!(
        peer,
        jsonEncode({
          'v': 1,
          'ts': 1,
          'e': [uri],
        }),
      );
      try {
        await Future<void>.delayed(const Duration(milliseconds: 1000));
        expect(h.admissionReads, greaterThan(0));
        expect(h.joined, [uri]);
        h.admissionHandler = null;
        gate.complete(false);
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(h.joined, [uri]);
      } finally {
        if (!gate.isCompleted) gate.complete(false);
      }
    },
  );

  test(
    'transport-key exchange registers the physical hole-punch target',
    () async {
      final identity = _identity().nodeId;
      final device = _peer(0x41);
      final sender = _Harness(
        transportIdentity: BootstrapInvite.parse(_inviteUri(0x41)),
      )..selfNode = device;
      final receiver = _Harness(injectPunch: true)..selfNode = _peer(0x51);
      addTearDown(sender.svc.dispose);
      addTearDown(receiver.svc.dispose);
      receiver.messaging.verifiedDevices[device.hex] = identity;
      receiver.punchHandler = (target) async {
        final node = NodeId(target);
        if (!receiver.registeredTransportPeers.contains(node.hex)) {
          return (connected: false, reason: 'peer not yet exchanged');
        }
        receiver.admittedDevices.add(node.hex);
        return (connected: true, reason: 'direct session up');
      };
      await sender.svc.maybeShare(_peer(0x51));
      final body = sender.messaging.sentEndpoints.single.$2;
      receiver.messaging.onP2PEndpoints!(identity, body);
      await pumpEventQueue();
      expect(
        await receiver.svc.ensureReady(
          identity,
          budget: const Duration(milliseconds: 1),
        ),
        isTrue,
      );
      expect(receiver.registeredTransportPeers, contains(device.hex));
      expect(receiver.registeredTransportPeers, isNot(contains(identity.hex)));
      expect(receiver.svc.routeFor(identity), device);
      final sent = jsonDecode(body) as Map;
      for (final uri in sent['e'] as List) {
        final invite = BootstrapInvite.parse(uri as String);
        expect(invite.nodeId, device);
        expect(invite.nonce, BootstrapInvite.parse(_inviteUri(0x41)).nonce);
      }
    },
  );

  test(
    'declared device alone cannot authorize a transport-key candidate',
    () async {
      final h = _Harness(injectPunch: true);
      addTearDown(h.svc.dispose);
      h.messaging.onP2PEndpoints!(
        _peer(0x71),
        jsonEncode({
          'v': 1,
          'ts': 7,
          'd': _peer(0x72).hex,
          'e': [_inviteUri(0x72)],
        }),
      );
      await pumpEventQueue();
      expect(h.joined, isEmpty);
      expect(h.svc.knownEndpoints(_peer(0x72)), isEmpty);
    },
  );

  test('a contact share joins each physical endpoint once when dial fails', () {
    fakeAsync((time) {
      final h = _Harness();
      final identity = _peer(0x71);
      final device = _peer(0x72);
      final endpoints = [
        _inviteUri(0x72, host: '192.0.2.9'),
        _inviteUri(0x72, host: '192.0.2.10'),
      ];
      h.messaging.verifiedDevices[device.hex] = identity;
      h.messaging.onP2PEndpoints!(
        identity,
        jsonEncode({'v': 1, 'ts': 7, 'd': device.hex, 'e': endpoints}),
      );
      time.flushMicrotasks();
      unawaited(
        h.svc.ensureReady(identity, budget: const Duration(milliseconds: 1)),
      );
      time.elapse(const Duration(seconds: 8));

      expect(h.joined, endpoints);
      expect(h.svc.knownEndpoints(identity), endpoints);
      expect(h.svc.knownEndpoints(device), endpoints);
      h.svc.dispose();
    });
  });

  test('transport invite must name this running node before sharing', () async {
    final h = _Harness(
      transportIdentity: BootstrapInvite.parse(_inviteUri(0x41)),
    )..selfNode = _peer(0x42);
    addTearDown(h.svc.dispose);
    await h.svc.maybeShare(_peer(1));
    expect(h.messaging.sentEndpoints, isEmpty);
  });


  // MY OWN MASTER, on the live leg. Measured on the clean two-device stand
  // (2026-09-22): with the master's device already known to the linked side,
  // every acknowledgement still went to the identity — which resolves to one
  // device and travels by the mailbox.
  group('routeIncludingMaster', () {
    final identity = _peer(0x71);
    final master = _peer(0x72);
    final contact = _peer(0x73);
    final contactDevice = _peer(0x74);

    test('a send to my own identity goes to my master device', () {
      expect(
        routeIncludingMaster(
          peer: identity,
          contactRoute: null,
          masterDevice: master,
          selfIdentity: identity,
        ),
        master,
      );
    });

    test("a contact's live device still wins", () {
      expect(
        routeIncludingMaster(
          peer: contact,
          contactRoute: contactDevice,
          masterDevice: master,
          selfIdentity: identity,
        ),
        contactDevice,
      );
    });

    test('a contact is never routed to my master', () {
      // The rewrite is for my own identity ONLY. A slip here would hand a
      // contact's frames to my own other device.
      expect(
        routeIncludingMaster(
          peer: contact,
          contactRoute: null,
          masterDevice: master,
          selfIdentity: identity,
        ),
        isNull,
      );
    });

    test('with no named master nothing changes', () {
      // The master itself, and a pair whose master runs an older build.
      expect(
        routeIncludingMaster(
          peer: identity,
          contactRoute: null,
          masterDevice: null,
          selfIdentity: identity,
        ),
        isNull,
      );
    });

    test('a master whose device IS the identity is not rewritten', () {
      expect(
        routeIncludingMaster(
          peer: identity,
          contactRoute: null,
          masterDevice: identity,
          selfIdentity: identity,
        ),
        isNull,
      );
    });
  });

  _messagingWarmTests();

  test('maybeShare mints one bootstrap URI per LAN address', () async {
    final h = _Harness();
    await h.svc.maybeShare(_peer(1));
    expect(h.messaging.sentEndpoints, hasLength(1));
    final body = jsonDecode(h.messaging.sentEndpoints.single.$2) as Map;
    expect(body['v'], 1);
    final uris = (body['e'] as List).cast<String>();
    expect(uris, hasLength(2));
    expect(uris[0], contains('t=tcp://192.168.1.70:9000'));
    expect(uris[1], contains('t=tcp://10.0.0.5:9000'));
    // Each URI is a redeemable invite carrying our identity.
    final invite = BootstrapInvite.parse(uris.first);
    expect(invite.publicKey, _identity().publicKey);
    expect(invite.transport, 'tcp://192.168.1.70:9000');
  });

  /// THE SENDING HALF of the attribution fix, guarded on its own.
  ///
  /// The receiving tests below inject a frame that already names its device,
  /// so none of them notices if the sender stops putting the name on the wire
  /// — measured by weakening exactly that and watching them all stay green.
  /// Without this line the fix would quietly come undone and every byte
  /// between a person's own devices would go back to the relay.
  test('a share says which of my devices minted it', () async {
    final h = _Harness();
    h.selfNode = _peer(0x31);
    await h.svc.maybeShare(_peer(1));
    final body = jsonDecode(h.messaging.sentEndpoints.single.$2) as Map;
    expect(
      body['d'],
      _peer(0x31).hex,
      reason:
          'both devices publish under the identity key, so nothing else in '
          'this frame can tell the receiver which of them sent it',
    );
  });

  test(
    'maybeShare preserves a QUIC listener scheme for media datagrams',
    () async {
      final h = _Harness(addresses: ['192.168.1.70'], listenScheme: 'quic');
      await h.svc.maybeShare(_peer(1));
      final body = jsonDecode(h.messaging.sentEndpoints.single.$2) as Map;
      final uri = (body['e'] as List).single as String;
      expect(BootstrapInvite.parse(uri).transport, 'quic://192.168.1.70:9000');
    },
  );

  test(
    'maybeShare appends the srflx listener candidate after LAN addresses',
    () async {
      final h = _Harness(
        addresses: ['192.168.1.70'],
        listenTransports: [
          'srflx://203.0.113.42:61812', // observed external addr (probe port)
          'srflx://203.0.113.42:52001', // same IP re-observed — dedup
          'srflx://192.168.1.70:40000', // private observation — same-NAT peer
          'tcp://203.0.113.42:5556', // other listener port — not ours
          'tcp://0.0.0.0:9000', // wildcard — never dialable
          'obfs4-tcp://198.51.100.9:5599', // non-tcp scheme
        ],
      );
      await h.svc.maybeShare(_peer(1));
      final body = jsonDecode(h.messaging.sentEndpoints.single.$2) as Map;
      final uris = (body['e'] as List).cast<String>();
      expect(uris, hasLength(2));
      expect(uris[0], contains('t=tcp://192.168.1.70:9000'));
      expect(uris[1], contains('t=tcp://203.0.113.42:9000'));
    },
  );

  test(
    'maybeShare mints LAN-only when the listener snapshot is unavailable',
    () async {
      final h = _Harness(addresses: ['192.168.1.70']);
      await h.svc.maybeShare(_peer(1));
      final body = jsonDecode(h.messaging.sentEndpoints.single.$2) as Map;
      final uris = (body['e'] as List).cast<String>();
      expect(uris, hasLength(1));
      expect(uris.single, contains('t=tcp://192.168.1.70:9000'));
    },
  );

  test(
    'maybeShare is silent when policy denies or listener is loopback-only',
    () async {
      final denied = _Harness(allows: false);
      await denied.svc.maybeShare(_peer(1));
      expect(denied.messaging.sentEndpoints, isEmpty);

      final loopback = _Harness(lanListen: false);
      await loopback.svc.maybeShare(_peer(1));
      expect(loopback.messaging.sentEndpoints, isEmpty);
    },
  );

  test('maybeShare throttles repeats; force bypasses', () async {
    final h = _Harness();
    final peer = _peer(1);
    await h.svc.maybeShare(peer);
    await h.svc.maybeShare(peer);
    expect(h.messaging.sentEndpoints, hasLength(1));
    h.now = h.now.add(const Duration(minutes: 4));
    await h.svc.maybeShare(peer);
    expect(h.messaging.sentEndpoints, hasLength(2));
    await h.svc.maybeShare(peer, force: true);
    expect(h.messaging.sentEndpoints, hasLength(3));
  });

  test(
    'inbound frame: consenting side replies and dials until admitted',
    () async {
      final h = _Harness();
      final peer = _peer(2);
      final frame = jsonEncode({
        'v': 1,
        'ts': 111,
        'e': [_inviteUri(2)],
      });
      // First joined dial "brings the session up".
      h.messaging.onP2PEndpoints!(peer, frame);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(h.joined, hasLength(1));
      h.admitted = true;
      await Future<void>.delayed(const Duration(milliseconds: 500));
      // Replied with our endpoints (symmetric warm-up).
      expect(h.messaging.sentEndpoints, hasLength(1));
      expect(h.svc.knownEndpoints(peer), hasLength(1));
    },
  );

  test('inbound frame: denied policy means no dial and no reply', () async {
    final h = _Harness(allows: false);
    final peer = _peer(2);
    h.messaging.onP2PEndpoints!(
      peer,
      jsonEncode({
        'v': 1,
        'ts': 5,
        'e': [_inviteUri(2)],
      }),
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(h.joined, isEmpty);
    expect(h.messaging.sentEndpoints, isEmpty);
    expect(h.svc.knownEndpoints(peer), isEmpty);
  });

  test('inbound frame: an endpoint naming a THIRD party is never dialed, the '
      "peer's own endpoint after it still is", () async {
    final h = _Harness();
    final peer = _peer(2);
    final foreign = _inviteUri(77, host: '192.168.1.66');
    final own = _inviteUri(2);
    // An ACCEPTED contact — transport admission proves only that — offers a
    // stranger's identity/address first, then its own.
    h.messaging.onP2PEndpoints!(
      peer,
      jsonEncode({
        'v': 1,
        'ts': 1,
        'e': [foreign, own],
      }),
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    // The foreign candidate was skipped, not merely deferred; the peer's own
    // candidate was still redeemed (skip must not abort the whole dial).
    expect(h.joined, [own]);
    h.admitted = true;
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(h.joined, [own]);
  });

  test(
    'inbound frame: an unparseable endpoint is dropped, not dialed',
    () async {
      final h = _Harness();
      final peer = _peer(2);
      h.messaging.onP2PEndpoints!(
        peer,
        jsonEncode({
          'v': 1,
          'ts': 1,
          'e': ['tcp://192.168.1.66:9000'], // bare address, no identity at all
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(h.joined, isEmpty);
    },
  );

  test('inbound frame: stale ts never regresses newer endpoints', () async {
    final h = _Harness();
    h.admitted = true; // no dial loops — isolate the fold logic
    final peer = _peer(3);
    String frame(int ts, String host) => jsonEncode({
      'v': 1,
      'ts': ts,
      'e': [_inviteUri(3, host: host)],
    });
    h.messaging.onP2PEndpoints!(peer, frame(200, '192.168.1.20'));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    h.messaging.onP2PEndpoints!(peer, frame(100, '192.168.1.10'));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(h.svc.knownEndpoints(peer).single, contains('192.168.1.20'));
  });

  for (final allowed in [true, false]) {
    test('new endpoints during a pending join (consent=$allowed)', () {
      fakeAsync((time) {
        final h = _Harness();
        final original = _inviteUri(3, host: '192.0.2.9');
        final abandoned = _inviteUri(3, host: '192.0.2.10');
        final intermediate = _inviteUri(3, host: '192.0.2.20');
        final replacement = _inviteUri(3, host: '192.0.2.30');
        final pending = Completer<void>();
        h.joinHandler = (uri) async {
          if (uri == original) await pending.future;
          if (uri == replacement) h.admitted = true;
        };
        void offer(int stamp, List<String> uris) {
          h.messaging.onP2PEndpoints!(
            _peer(3),
            jsonEncode({'v': 1, 'ts': stamp, 'e': uris}),
          );
          time.flushMicrotasks();
        }

        offer(1, [original, abandoned]);
        expect(h.joined, [original]);
        offer(2, [intermediate]);
        offer(3, [replacement]);
        expect(h.svc.knownEndpoints(_peer(3)), [replacement]);
        expect(h.joined, [original], reason: 'registrations stay serialized');
        h.allows = allowed;
        pending.complete();
        time.flushMicrotasks();
        expect(h.joined, [original, if (allowed) replacement]);
        time.elapse(const Duration(seconds: 2));
        expect(h.joined, [original, if (allowed) replacement]);
        h.svc.dispose();
      });
    });
  }

  for (final changedAddress in [true, false]) {
    test(
      'admission polling on an endpoint reshare (changed=$changedAddress)',
      () {
        fakeAsync((time) {
          final h = _Harness();
          final peer = _peer(3);
          final original = _inviteUri(3, host: '192.0.2.9');
          final replacement = _inviteUri(3, host: '192.0.2.30');
          h.joinHandler = (uri) async {
            if (uri == replacement) h.admitted = true;
          };
          void offer(int stamp, String uri) {
            h.messaging.onP2PEndpoints!(
              peer,
              jsonEncode({
                'v': 1,
                'ts': stamp,
                'e': [uri],
              }),
            );
            time.flushMicrotasks();
          }

          offer(1, original);
          expect(h.joined, [original]);
          offer(2, changedAddress ? replacement : original);
          expect(h.joined, [original, if (changedAddress) replacement]);
          time.elapse(const Duration(seconds: 2));
          expect(h.joined, [original, if (changedAddress) replacement]);
          h.svc.dispose();
        });
      },
    );
  }

  test('a new address retires a pending admission read', () {
    fakeAsync((time) {
      final h = _Harness();
      final peer = _peer(3);
      final original = _inviteUri(3, host: '192.0.2.9');
      final replacement = _inviteUri(3, host: '192.0.2.30');
      final pending = Completer<bool>();
      void offer(int stamp, String uri) {
        h.messaging.onP2PEndpoints!(
          peer,
          jsonEncode({
            'v': 1,
            'ts': stamp,
            'e': [uri],
          }),
        );
        time.flushMicrotasks();
      }

      offer(1, original);
      h.admissionHandler = () => pending.future;
      time.elapse(const Duration(milliseconds: 400));
      expect(h.admissionReads, 2, reason: 'the old admission poll started');
      h.admissionHandler = null;
      offer(2, replacement);
      expect(h.joined, [original, replacement]);
      pending.complete(true); // A stale positive must not own the new dial.
      time.flushMicrotasks();
      expect(h.joined, [original, replacement]);
      h.svc.dispose();
    });
  });

  test('ensureReady is true immediately on an admitted session', () async {
    final h = _Harness()..admitted = true;
    expect(await h.svc.ensureReady(_peer(4)), isTrue);
  });

  test(
    'call readiness reuses a live physical device without another punch',
    () async {
      final h = _Harness(injectPunch: true)..messagingAllows = true;
      final identity = _peer(0x71);
      final device = _peer(0x72);
      h.admittedDevices.add(device.hex);
      h.messaging.onP2PEndpoints!(
        identity,
        jsonEncode({
          'v': 1,
          'ts': 7,
          'd': device.hex,
          'e': [_inviteUri(0x71, host: '192.168.1.72')],
        }),
      );
      await pumpEventQueue();
      await h.svc.warmForMessaging(identity);
      expect(h.svc.routeFor(identity), device);
      await pumpEventQueue();
      h.messaging.sentEndpoints.clear();
      h.now = h.now.add(const Duration(minutes: 3));
      await h.svc.warmForMessaging(identity);
      await pumpEventQueue();
      expect(h.messaging.sentEndpoints, isEmpty);

      h.punchCalls.clear();
      expect(
        await h.svc.ensureReady(
          identity,
          budget: const Duration(milliseconds: 1),
        ),
        true,
      );
      await pumpEventQueue();
      expect(h.messaging.sentEndpoints.map((entry) => entry.$1), [identity]);
      expect(
        h.punchCalls,
        isEmpty,
        reason:
            'the admitted session is keyed by the physical device, not the contact identity',
      );
      // A stale cached physical route must not hide a live canonical session.
      h.admittedDevices.remove(device.hex);
      h.admittedDevices.add(identity.hex);
      expect(await h.svc.ensureReady(identity), true);
      expect(h.punchCalls, isEmpty);
      h.allows = false;
      expect(await h.svc.ensureReady(identity), false);
      h.svc.dispose();
    },
  );

  test('ensureReady dials known endpoints and reports within budget', () async {
    final h = _Harness();
    final peer = _peer(5);
    h.messaging.onP2PEndpoints!(
      peer,
      jsonEncode({
        'v': 1,
        'ts': 1,
        'e': [_inviteUri(5)],
      }),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    h.admitted = true; // the dial "landed"
    expect(
      await h.svc.ensureReady(peer, budget: const Duration(milliseconds: 400)),
      isTrue,
    );

    h.admitted = false;
    expect(
      await h.svc.ensureReady(
        _peer(6),
        budget: const Duration(milliseconds: 200),
      ),
      isFalse,
    );
  });

  test('ensureReady is false without consent', () async {
    final h = _Harness(allows: false)..admitted = true;
    expect(await h.svc.ensureReady(_peer(7)), isFalse);
  });

  // ── Strict call-time dial ladder (real-P2P Stage B) ──────────────────────

  test('ensureReady admitted short-circuits before any dial or punch, and '
      'force-reshares with a reshare request', () async {
    final h = _Harness(injectPunch: true)..admitted = true;
    final peer = _peer(8);
    expect(await h.svc.ensureReady(peer), isTrue);
    // Neither the host dial nor the punch runs when a session already exists.
    expect(h.joined, isEmpty);
    expect(h.punchCalls, isEmpty);
    expect(h.svc.lastFallbackReason(peer), isNull);
    // The forced reshare is unawaited — let it flush, then assert it went out
    // with the mutual reshare-request flag set.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(h.messaging.sentEndpoints, hasLength(1));
    final body = jsonDecode(h.messaging.sentEndpoints.single.$2) as Map;
    expect(body['r'], 1);
  });

  test(
    'admitted calls share only identical recent mutual offers',
    () async {
      final h = _Harness(addresses: ['10.0.0.1'])..admitted = true;
      addTearDown(h.svc.dispose);
      final peer = _peer(8);
      Future<void> check(int count) async {
        expect(await h.svc.ensureReady(peer), isTrue);
        await pumpEventQueue();
        expect(h.messaging.sentEndpoints, hasLength(count));
        expect(jsonDecode(h.messaging.sentEndpoints.last.$2)['r'], 1);
      }

      await check(1);
      await check(1);
      h.addresses = ['10.0.0.2'];
      await check(2);
      h.now = h.now.add(const Duration(seconds: 3));
      await check(3);
      h.admitted = false;
      await h.svc.ensureReady(peer, budget: Duration.zero);
      await pumpEventQueue();
      expect(h.messaging.sentEndpoints, hasLength(4));
      h.admitted = true;
      await check(4);
    },
  );

  test(
    'ensureReady force-reshares at call time even inside the throttle',
    () async {
      final h = _Harness(injectPunch: true);
      final peer = _peer(9);
      // Prime the throttle: a normal share was just sent.
      await h.svc.maybeShare(peer);
      expect(h.messaging.sentEndpoints, hasLength(1));
      // A call-time ensureReady must reshare anyway (bypass throttle) and mark
      // the frame so the peer reshares too — the Stage B one-sided-exchange fix.
      await h.svc.ensureReady(peer, budget: const Duration(milliseconds: 1));
      expect(h.messaging.sentEndpoints.length, greaterThanOrEqualTo(2));
      final body = jsonDecode(h.messaging.sentEndpoints.last.$2) as Map;
      expect(body['r'], 1);
    },
  );

  test(
    'ensureReady runs the explicit punch before relay and records the reason',
    () async {
      final h = _Harness(
        injectPunch: true,
        punchResult: (connected: false, reason: 'no NAT reflector'),
      );
      final peer = _peer(10);
      final ok = await h.svc.ensureReady(
        peer,
        budget: const Duration(milliseconds: 1),
      );
      expect(ok, isFalse);
      // The punch was attempted (before falling back to relay) for this peer.
      expect(h.punchCalls, hasLength(1));
      expect(h.punchCalls.single, peer.bytes);
      // Structured, address-free reason is available for the badge / log.
      expect(h.svc.lastFallbackReason(peer), 'no NAT reflector');
    },
  );

  test('ensureReady returns true when the explicit punch connects', () async {
    final h = _Harness(
      injectPunch: true,
      punchResult: (connected: true, reason: 'direct session up'),
    );
    final peer = _peer(11);
    final ok = await h.svc.ensureReady(
      peer,
      budget: const Duration(milliseconds: 1),
    );
    expect(ok, isTrue);
    expect(h.punchCalls, hasLength(1));
    expect(h.svc.lastFallbackReason(peer), isNull);
  });

  test(
    'NAT punch uses the contact device registered by endpoint exchange',
    () async {
      final h = _Harness(injectPunch: true);
      addTearDown(h.svc.dispose);
      final identity = _peer(0x71);
      final device = _peer(0x72);
      h.punchHandler = (target) async {
        if (NodeId(target) != device) {
          return (connected: false, reason: 'peer not yet exchanged');
        }
        h.admittedDevices.add(device.hex);
        return (connected: true, reason: 'direct session up');
      };
      h.messaging.onP2PEndpoints!(
        identity,
        jsonEncode({
          'v': 1,
          'ts': 7,
          'd': device.hex,
          // Devices present the identity's key, as on the physical phone.
          'e': [_inviteUri(0x71)],
        }),
      );
      await pumpEventQueue();

      expect(
        await h.svc.ensureReady(
          identity,
          budget: const Duration(milliseconds: 1),
        ),
        isTrue,
      );
      expect(h.punchCalls.map((p) => NodeId(p)), [device]);
      expect(h.svc.routeFor(identity), device);
      expect(h.svc.lastFallbackReason(identity), isNull);
    },
  );

  test('NAT punch tries the next contact device after one fails', () async {
    final h = _Harness(injectPunch: true);
    addTearDown(h.svc.dispose);
    final identity = _peer(0x71);
    final first = _peer(0x72), second = _peer(0x73);
    h.punchHandler = (target) async {
      if (NodeId(target) != second) {
        return (connected: false, reason: 'direct QUIC failed');
      }
      h.admittedDevices.add(second.hex);
      return (connected: true, reason: 'direct session up');
    };
    for (final entry in [(first, 7), (second, 8)]) {
      h.messaging.onP2PEndpoints!(identity, jsonEncode({
        'v': 1, 'ts': entry.$2, 'd': entry.$1.hex,
        'e': [_inviteUri(0x71)],
      }));
      await pumpEventQueue();
    }
    expect(await h.svc.ensureReady(identity,
      budget: const Duration(milliseconds: 1)), isTrue);
    expect(h.punchCalls.map((p) => NodeId(p)), [first, second]);
    expect(h.svc.routeFor(identity), second);
  });

  test('NAT punch cannot target a foreign device through an unpinned invite', () async {
    final h = _Harness(injectPunch: true);
    addTearDown(h.svc.dispose);
    final identity = _peer(0x71), claimedDevice = _peer(0x72);
    h.messaging.onP2PEndpoints!(identity, jsonEncode({
      'v': 1, 'ts': 7, 'd': claimedDevice.hex,
      'e': [_inviteUri(0x79)],
    }));
    await pumpEventQueue();
    expect(await h.svc.ensureReady(identity,
      budget: const Duration(milliseconds: 1)), isFalse);
    expect(h.punchCalls.map((p) => NodeId(p)), [identity]);
    expect(h.svc.routeFor(identity), isNull);
  });

  test('NAT punch does not accept success after consent is withdrawn', () async {
    final h = _Harness(injectPunch: true);
    addTearDown(h.svc.dispose);
    h.punchHandler = (_) async {
      h.allows = false;
      return (connected: true, reason: 'direct session up');
    };
    expect(await h.svc.ensureReady(_peer(0x71),
      budget: const Duration(milliseconds: 1)), isFalse);
    expect(h.punchCalls, hasLength(1));
  });

  test(
    'ensureReady skips the punch when the host/LAN dial admits first',
    () async {
      final h = _Harness(injectPunch: true, admitOnJoin: true);
      final peer = _peer(12);
      // The peer shared a dialable endpoint; redeeming it "brings the session up".
      h.messaging.onP2PEndpoints!(
        peer,
        jsonEncode({
          'v': 1,
          'ts': 1,
          'e': [_inviteUri(12)],
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      // admitOnJoin already flipped admitted via the inbound dial; ensureReady
      // must short-circuit at rung 1 without ever reaching the punch.
      final ok = await h.svc.ensureReady(peer);
      expect(ok, isTrue);
      expect(h.punchCalls, isEmpty);
    },
  );

  test(
    'ensureReady without a punch adapter falls back to relay cleanly',
    () async {
      // No punch injected (loopback/dev stack): the ladder ends at relay with a
      // generic reason, never throwing.
      final h = _Harness(injectPunch: false);
      final peer = _peer(13);
      final ok = await h.svc.ensureReady(
        peer,
        budget: const Duration(milliseconds: 1),
      );
      expect(ok, isFalse);
      expect(h.punchCalls, isEmpty);
      expect(h.svc.lastFallbackReason(peer), 'direct session unavailable');
    },
  );

  test(
    'inbound frame with reshare request forces a reply past the throttle',
    () async {
      final h = _Harness();
      final peer = _peer(14);
      h.admitted = true; // isolate the reply path from dial loops
      // Prime the throttle with a normal share.
      await h.svc.maybeShare(peer);
      expect(h.messaging.sentEndpoints, hasLength(1));
      // A throttled frame (no 'r') within the window: reply is suppressed.
      h.messaging.onP2PEndpoints!(
        peer,
        jsonEncode({
          'v': 1,
          'ts': 10,
          'e': [
            'veil:bootstrap?pk=AAAA&t=tcp://192.168.1.9:9000&a=ed25519&nc=BB',
          ],
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(
        h.messaging.sentEndpoints,
        hasLength(1),
        reason: 'throttled reply',
      );
      // A reshare-requested frame forces a fresh reply despite the throttle.
      h.messaging.onP2PEndpoints!(
        peer,
        jsonEncode({
          'v': 1,
          'ts': 11,
          'r': 1,
          'e': [
            'veil:bootstrap?pk=AAAA&t=tcp://192.168.1.9:9000&a=ed25519&nc=BB',
          ],
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(h.messaging.sentEndpoints, hasLength(2), reason: 'forced reply');
      // The forced reply does NOT re-request a reshare (settles in one round).
      final reply = jsonDecode(h.messaging.sentEndpoints.last.$2) as Map;
      expect(reply.containsKey('r'), isFalse);
    },
  );

  test(
    'a sibling share arriving AS the identity is re-keyed by its invites',
    () async {
      // Mail between my own devices is sealed AS the identity, so the wire
      // source of a sibling's endpoint share can be MY OWN node id. The
      // candidates must land under the device each invite presents — and a
      // candidate presenting a node outside my identity document must die
      // exactly as it always did.
      final h = _Harness();
      final sibling = _peer(0x21);
      final third = _peer(0x22);
      h.ownDevices.add(sibling.hex);
      final me = _identity().nodeId;

      h.messaging.onP2PEndpoints!(
        me,
        jsonEncode({
          'v': 1,
          'ts': 5,
          'r': 1,
          'e': [_inviteUri(0x21), _inviteUri(0x22)],
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(h.svc.knownEndpoints(sibling), [_inviteUri(0x21)]);
      expect(
        h.svc.knownEndpoints(third),
        isEmpty,
        reason: 'a third party never enters through the sibling door',
      );
      expect(
        h.svc.knownEndpoints(me),
        isEmpty,
        reason: 'nothing is ever stored under my own name',
      );
      expect(h.joined, [
        _inviteUri(0x21),
      ], reason: 'the sibling candidate is dialed');
      expect(
        h.messaging.sentEndpoints.single.$1.hex,
        sibling.hex,
        reason: 'the reply goes to the device, not to my own name',
      );
    },
  );

  test(
    "the master's identity-key candidates reach a sibling by ADDRESS",
    () async {
      // Devices SHARE the identity key, so every candidate the master mints
      // presents the same node id the sibling's own shares do. The transport
      // address is the only discriminator: the sibling must dial the
      // master's address and must NOT dial its own echoed one.
      final h = _Harness();
      final identity = _identity().nodeId;
      h.selfNode = _peer(0x31); // this node is the SIBLING
      h.ownDevices.add(identity.hex);

      String identityUri(String host) => BootstrapInvite(
        publicKey: _identity().publicKey,
        nonce: _identity().nonce,
        transport: 'tcp://$host:9000',
      ).toUri();
      // The echo is byte-for-byte what THIS node currently mints (harness
      // addresses include 192.168.1.70 at listen port 9000); the master's
      // candidate carries the same identity key at ITS address.
      final echo = identityUri('192.168.1.70');
      final master = identityUri('192.168.1.50');

      h.messaging.onP2PEndpoints!(
        identity,
        jsonEncode({
          'v': 1,
          'ts': 9,
          'e': [echo, master],
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(
        h.svc.knownEndpoints(identity),
        [master],
        reason: "the sibling keeps the master's address, drops its echo",
      );
      expect(
        h.joined,
        [master],
        reason: 'dialing pins the identity key — what the master presents',
      );
    },
  );

  /// THE NAME THE DEVICE GROUP ACTUALLY DIALS.
  ///
  /// The test above is the old behaviour and stays true: with nothing to say
  /// otherwise, a sibling's address lands under the identity, because that is
  /// the key both devices publish under and the only one a candidate presents.
  ///
  /// But the device group addresses a sibling by its DEVICE id, and that
  /// bucket was therefore empty — measured on the stand (2026-09-21) as
  /// `knownPeerEndpoints: 0` for the sibling and 2 for the identity, in both
  /// directions, with the live leg never arriving and the mirror landing
  /// eighty-five seconds later out of a relay while both devices sat on one
  /// machine.
  ///
  /// So the sender says which device it is, and that is trustworthy exactly
  /// here: only my own identity can authenticate as my own identity.
  test('a device that names itself is filed under the name it is dialed by', () async {
    final h = _Harness();
    final identity = _identity().nodeId;
    final linked = _peer(0x41);
    // THIS node is the MASTER, and the share comes from its linked device.
    //
    // That direction is the one the fix is for: a master addresses its members
    // by DEVICE id, so that is the bucket the device group dials and the one
    // that was empty. The other direction needs nothing — a linked device
    // knows its master only as the IDENTITY and dials it by that name, which
    // is where a share without a declaration already lands.
    h.selfNode = _peer(0x31);
    h.ownDevices
      ..add(identity.hex)
      ..add(linked.hex);

    String identityUri(String host) => BootstrapInvite(
      publicKey: _identity().publicKey,
      nonce: _identity().nonce,
      transport: 'tcp://$host:9000',
    ).toUri();
    final echo = identityUri('192.168.1.70');
    final linked_ = identityUri('192.168.1.50');

    h.messaging.onP2PEndpoints!(
      identity,
      jsonEncode({
        'v': 1,
        'ts': 9,
        'd': linked.hex,
        'e': [echo, linked_],
      }),
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));

    expect(
      h.svc.knownEndpoints(linked),
      [linked_],
      reason:
          'the device group dials this name, and it is the one that had '
          'nothing under it while every byte went by relay',
    );
    expect(
      h.svc.knownEndpoints(identity),
      isEmpty,
      reason:
          'a named sibling is not ALSO filed under the shared identity — with '
          'three devices that bucket would mix two of them together',
    );
    expect(
      h.joined,
      [linked_],
      reason:
          "the echo is still dropped, and the candidate is dialed although it "
          "presents the IDENTITY's key rather than the device id it is filed "
          "under — a sibling mints under the shared key",
    );
    expect(
      h.messaging.sentEndpoints.single.$1.hex,
      linked.hex,
      reason: 'the reply goes to the device that named itself',
    );
  });

  /// CONTROL. An echo dressed as a sibling must not make this node dial
  /// itself: a claim naming THIS node is refused and the presented key
  /// decides, exactly as before.
  test('a share that names THIS node is not taken at its word', () async {
    final h = _Harness();
    final identity = _identity().nodeId;
    h.selfNode = _peer(0x31);
    h.ownDevices.add(identity.hex);

    String identityUri(String host) => BootstrapInvite(
      publicKey: _identity().publicKey,
      nonce: _identity().nonce,
      transport: 'tcp://$host:9000',
    ).toUri();
    final master = identityUri('192.168.1.50');

    h.messaging.onP2PEndpoints!(
      identity,
      jsonEncode({
        'v': 1,
        'ts': 9,
        'd': _peer(0x31).hex, // "I am you"
        'e': [master],
      }),
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));

    expect(
      h.svc.knownEndpoints(_peer(0x31)),
      isEmpty,
      reason: 'nothing is ever stored under this node own name',
    );
    expect(
      h.svc.knownEndpoints(identity),
      [master],
      reason: 'the claim is refused, so the presented key decides as before',
    );
  });
}

/// The messaging warm — the link that gives a CONVERSATION a direct route.
///
/// Until this existed the ladder was reachable only from `call_service`, so no
/// chat ever had a direct session and every message went through the mailbox.
/// The gate is per contact and defaults to off, so the tests below are as much
/// about what it must NOT do.
void _messagingWarmTests() {
  test('no opt-in for the contact ⇒ the ladder never runs', () async {
    final h = _Harness()..messagingAllows = false;
    await h.svc.warmForMessaging(_peer(0x21));
    expect(
      h.messaging.sentEndpoints,
      isEmpty,
      reason:
          'a conversation with no per-contact opt-in must not so much as '
          'share an endpoint — that address is the whole privacy cost',
    );
    expect(h.joined, isEmpty);
  });

  test(
    'revocation during address discovery cancels an automatic share and punch',
    () async {
      final h = _Harness(injectPunch: true)..messagingAllows = true;
      addTearDown(h.svc.dispose);
      h.duringMint = () => h.messagingAllows = false;
      await h.svc.warmForMessaging(_peer(0x22));
      expect(h.messagingAllows, isFalse);
      expect(h.messaging.sentEndpoints, isEmpty);
      expect(h.punchCalls, isEmpty);
    },
  );

  test('LAN endpoint sharing rechecks policy after address discovery', () async {
    final h = _Harness();
    addTearDown(h.svc.dispose);
    final peer = _peer(0x22);
    h.duringMint = () => h.allows = false;
    await h.svc.maybeShare(peer);
    expect(h.allows, isFalse);
    expect(h.messaging.sentEndpoints, isEmpty);
    h.duringMint = null;
    h.allows = true;
    await h.svc.maybeShare(peer);
    expect(h.messaging.sentEndpoints, hasLength(1));
  });

  test('opted in ⇒ the ladder runs and shares endpoints', () async {
    final h = _Harness()..messagingAllows = true;
    await h.svc.warmForMessaging(_peer(0x22));
    expect(
      h.messaging.sentEndpoints,
      hasLength(1),
      reason: 'the ladder starts with a forced mutual endpoint exchange',
    );
  });

  test('an existing direct session is left alone', () async {
    final h = _Harness()
      ..messagingAllows = true
      ..admitted = true;
    await h.svc.warmForMessaging(_peer(0x23));
    expect(
      h.messaging.sentEndpoints,
      isEmpty,
      reason:
          'already direct — re-running the ladder would reshare endpoints '
          'on a schedule the peer never asked for',
    );
  });

  // A ROUTE THAT APPEARS IS NEWS THE QUEUE NEEDS.
  //
  // The warm is fire-and-forget, so the frame that triggered it goes out the
  // old way and only the NEXT one was meant to benefit. That left everything
  // already queued sitting out a live-resend ladder — 20 s doubling — measured
  // against a session that takes about fifty seconds to come up. So the
  // backoff was always deepest exactly when the route finally worked, and the
  // mailbox copy won every race.
  //
  // Measured on the stand 2026-09-22, same pair, drain paused both times:
  // sent cold it never arrived in 180 s; sent with the session already warm it
  // arrived LIVE in 18 s.
  // A CONTACT'S SECOND DEVICE MUST NOT ERASE ITS FIRST.
  //
  // A contact's endpoints lived in one slot per identity, and the staleness
  // guard is keyed the same way — so the second device of a two-device peer
  // overwrote the first and the older share was then refused for good. When
  // the device holding the session went away this node had no address for the
  // survivor at all: measured on the stand 2026-09-22 with the mailbox drain
  // paused, nothing reached it in 202 s.
  //
  // Every share already declares its sender's device, so keeping both costs
  // no new wire format — only the decision not to overwrite.
  // WHICH NAME TO ADDRESS A PEER BY.
  //
  // `admitted(identity)` answers "some session exists to some device of this
  // identity", so the entry of a device that has gone keeps answering yes —
  // measured on the stand 2026-09-22 with that device killed and the mailbox
  // paused: both ends reported admitted and nothing arrived in 231 s.
  // `admitted(device)` matches the session's own node id and is the precise
  // question.
  test('a peer is addressed as the device its session ends at', () async {
    final h = _Harness()..messagingAllows = true;
    final contact = _peer(0x51);
    final device = _peer(0x52);
    h.messaging.onP2PEndpoints!(
      contact,
      jsonEncode({
        'v': 1,
        'ts': 7,
        'd': device.hex,
        'e': [_inviteUri(0x51, host: '192.168.1.51')],
      }),
    );
    await pumpEventQueue();

    expect(
      h.svc.routeFor(contact),
      isNull,
      reason:
          'nothing is admitted yet, so the identity the caller holds is still '
          'the answer — this must never invent a route',
    );

    h.admitted = true;
    await h.svc.warmForMessaging(contact);
    expect(
      h.svc.routeFor(contact)?.hex,
      device.hex,
      reason:
          'a live session names a device, and addressing it is what makes the '
          'route specific instead of "some device of this identity"',
    );

    // CONTROL: the device stops answering. Keeping a stale choice is exactly
    // the failure this exists to end, so it must fall back rather than hold on.
    h.admitted = false;
    h.now = h.now.add(const Duration(minutes: 5));
    await h.svc.warmForMessaging(contact);
    expect(
      h.svc.routeFor(contact),
      isNull,
      reason:
          'a device that no longer holds a session must be forgotten — a stale '
          'choice is what kept sends aimed at a device that had gone',
    );
  });

  // A ROUTE THAT HAS DIED MUST NOT SURVIVE THE WARM WINDOW.
  //
  // The warm throttle paces an expensive ladder, and for a peer whose route is
  // steady that is right. It is the wrong clock for "is the device I am
  // addressing still there": while the window runs, every frame is aimed at a
  // device that has gone, and the first thing that could notice is the warm the
  // throttle is about to refuse. Measured on the stand 2026-09-22 as a
  // 115-second switch to the peer's surviving device — about one whole window.
  test('a route that dies is noticed without waiting out the warm throttle', () async {
    final h = _Harness()..messagingAllows = true;
    final contact = _peer(0x61);
    final device = _peer(0x62);
    h.messaging.onP2PEndpoints!(
      contact,
      jsonEncode({
        'v': 1,
        'ts': 7,
        'd': device.hex,
        'e': [_inviteUri(0x61, host: '192.168.1.61')],
      }),
    );
    await pumpEventQueue();

    h.admitted = true;
    await h.svc.warmForMessaging(contact);
    expect(h.svc.routeFor(contact)?.hex, device.hex);
    final ladderRuns = h.messaging.sentEndpoints.length;

    // The device goes, and the next frame is INSIDE the warm window — which is
    // the whole case. Twenty-five seconds: past the route check, nowhere near
    // the two-minute ladder throttle.
    h.admitted = false;
    h.now = h.now.add(const Duration(seconds: 25));
    await h.svc.warmForMessaging(contact);

    expect(
      h.svc.routeFor(contact),
      isNull,
      reason:
          'the route outlived the session — every frame until the window '
          'expired would be addressed to a device that had gone',
    );
    expect(
      h.messaging.sentEndpoints.length,
      greaterThan(ladderRuns),
      reason:
          'forgetting the route is half of it; the ladder has to be allowed to '
          'run NOW rather than after the rest of the window',
    );
  });

  test('a live route is left alone inside the window', () async {
    // CONTROL for the test above: the check must not cost a working route its
    // place, nor re-run the ladder it is throttled out of.
    final h = _Harness()..messagingAllows = true;
    final contact = _peer(0x63);
    final device = _peer(0x64);
    h.messaging.onP2PEndpoints!(
      contact,
      jsonEncode({
        'v': 1,
        'ts': 7,
        'd': device.hex,
        'e': [_inviteUri(0x63, host: '192.168.1.63')],
      }),
    );
    await pumpEventQueue();

    h.admitted = true;
    await h.svc.warmForMessaging(contact);
    final ladderRuns = h.messaging.sentEndpoints.length;

    h.now = h.now.add(const Duration(seconds: 25));
    await h.svc.warmForMessaging(contact);

    expect(h.svc.routeFor(contact)?.hex, device.hex);
    expect(
      h.messaging.sentEndpoints,
      hasLength(ladderRuns),
      reason: 'the ladder throttle still governs a peer whose route is fine',
    );
  });

  test('the staleness check is throttled, not asked per frame', () async {
    // The reason this check sits behind a clock at all. A conversation puts
    // every ack and receipt through this call, and admission crosses the FFI —
    // asking per frame is the probe cost this service is written to avoid.
    final h = _Harness()..messagingAllows = true;
    final contact = _peer(0x65);
    final device = _peer(0x66);
    h.messaging.onP2PEndpoints!(
      contact,
      jsonEncode({
        'v': 1,
        'ts': 7,
        'd': device.hex,
        'e': [_inviteUri(0x65, host: '192.168.1.65')],
      }),
    );
    await pumpEventQueue();

    h.admitted = true;
    await h.svc.warmForMessaging(contact);
    // The check's clock starts at the first frame that HAS a route to check —
    // the warm above is the one that established it. Prime it, then measure.
    await h.svc.warmForMessaging(contact);
    final reads = h.admissionReads;

    for (var i = 0; i < 8; i++) {
      await h.svc.warmForMessaging(contact);
    }
    expect(
      h.admissionReads,
      reads,
      reason: 'eight frames inside the check window asked the daemon anyway',
    );

    h.now = h.now.add(const Duration(seconds: 21));
    await h.svc.warmForMessaging(contact);
    expect(
      h.admissionReads,
      greaterThan(reads),
      reason: 'past its own window the check has to actually run',
    );
  });

  test("a contact's two devices are both remembered", () async {
    final h = _Harness()..admitted = true; // isolate the fold from dialing
    final contact = _peer(0x41);
    final dev1 = _peer(0x42);
    final dev2 = _peer(0x43);

    String share(int ts, NodeId device, String host) => jsonEncode({
      'v': 1,
      'ts': ts,
      'd': device.hex,
      'e': [_inviteUri(0x41, host: host)],
    });

    h.messaging.onP2PEndpoints!(contact, share(10, dev1, '192.168.1.41'));
    await pumpEventQueue();
    // The SECOND device speaks later — under one slot this is what buried the
    // first one's address.
    h.messaging.onP2PEndpoints!(contact, share(20, dev2, '192.168.1.42'));
    await pumpEventQueue();

    expect(
      h.svc.knownEndpoints(dev1).single,
      contains('192.168.1.41'),
      reason:
          'the first device is the one that survives the peer going away — '
          'losing it is losing the only route to the survivor',
    );
    expect(
      h.svc.knownEndpoints(dev2).single,
      contains('192.168.1.42'),
      reason: 'and the device that spoke last is remembered as itself',
    );
    expect(
      h.svc.knownEndpoints(contact).single,
      contains('192.168.1.42'),
      reason:
          'CONTROL: the identity slot still holds whoever spoke last, exactly '
          'as before — every existing dial and reply reads it',
    );
  });

  for (final secondStamp in [100, 200]) {
    test('a second device is reachable with its own endpoint timestamp '
        '(timestamp=$secondStamp)', () {
      fakeAsync((time) {
        final h = _Harness()..messagingAllows = true;
        final peer = _peer(0x51);
        final first = _peer(0x52), second = _peer(0x53);
        h.messaging.verifiedDevices
          ..[first.hex] = peer
          ..[second.hex] = peer;
        h.admittedDevices.addAll([peer.hex, first.hex]);
        final firstUri = _inviteUri(0x52, host: '192.0.2.52');
        final secondUri = _inviteUri(0x53, host: '192.0.2.53');
        h.joinHandler = (uri) async {
          if (uri == secondUri) h.admittedDevices.add(second.hex);
        };

        void offer(NodeId device, int stamp, String uri) {
          h.messaging.onP2PEndpoints!(
            peer,
            jsonEncode({
              'v': 1,
              'ts': stamp,
              'd': device.hex,
              'e': [uri],
            }),
          );
          time.flushMicrotasks();
        }

        try {
          offer(first, 200, firstUri);
          unawaited(h.svc.warmForMessaging(peer));
          time.flushMicrotasks();
          expect(h.svc.routeFor(peer), first);

          offer(second, secondStamp, secondUri);
          time.elapse(const Duration(milliseconds: 400));
          expect(h.joined, [secondUri]);
          expect(h.svc.knownEndpoints(peer), [firstUri]);
          expect(h.svc.knownEndpoints(second), [secondUri]);

          offer(second, secondStamp - 1, _inviteUri(0x53, host: '192.0.2.99'));
          expect(h.svc.knownEndpoints(second), [secondUri]);

          h.admittedDevices.remove(first.hex);
          h.now = h.now.add(const Duration(seconds: 25));
          unawaited(h.svc.warmForMessaging(peer));
          time.flushMicrotasks();
          expect(h.svc.routeFor(peer), second);
        } finally {
          h.svc.dispose();
          time.flushMicrotasks();
        }
      });
    });
  }

  test('a share that declares no device still files under the identity', () async {
    // CONTROL for the whole mechanism: an older build sends no `d`, and must
    // keep working byte-for-byte.
    final h = _Harness()..admitted = true;
    final contact = _peer(0x44);
    h.messaging.onP2PEndpoints!(
      contact,
      jsonEncode({
        'v': 1,
        'ts': 5,
        'e': [_inviteUri(0x44, host: '192.168.1.44')],
      }),
    );
    await pumpEventQueue();
    expect(h.svc.knownEndpoints(contact).single, contains('192.168.1.44'));
  });

  test(
    'forced endpoint shares in the same millisecond have distinct timestamps',
    () async {
      final h = _Harness();
      addTearDown(h.svc.dispose);
      final peer = _peer(0x31);
      await h.svc.maybeShare(peer, force: true);
      await h.svc.maybeShare(peer, force: true);
      final stamps = [
        for (final (_, body) in h.messaging.sentEndpoints)
          (jsonDecode(body) as Map)['ts'],
      ];
      final now = h.now.millisecondsSinceEpoch;
      expect(stamps, [now, now + 1]);
    },
  );

  test('a direct session publishes its device before waking the outbox', () async {
    final h = _Harness()..messagingAllows = true;
    addTearDown(h.svc.dispose);
    final peer = _peer(0x31);
    final device = _peer(0x32);
    h.messaging.onP2PEndpoints!(
      peer,
      jsonEncode({
        'v': 1,
        'ts': 1,
        'd': device.hex,
        'e': [_inviteUri(0x31)],
      }),
    );
    await pumpEventQueue();
    final woken = <(NodeId, NodeId?)>[];
    h.svc.onDirectSessionUp = (peer) => woken.add((peer, h.svc.routeFor(peer)));

    // Admission has to ARRIVE DURING the ladder, which is the whole case:
    // `warmForMessaging` returns early when a session already exists, and a
    // peer that never becomes reachable is the control below.
    Timer(const Duration(milliseconds: 350), () => h.admitted = true);

    await h.svc.warmForMessaging(peer);

    expect(
      woken,
      [(peer, device)],
      reason: 'a retry started by the callback must see the admitted device',
    );
  });

  test(
    'an admitted contact device wakes the outbox once per route change',
    () async {
      final h = _Harness()..messagingAllows = true;
      addTearDown(h.svc.dispose);
      final peer = _peer(0x51);
      final first = _peer(0x52), second = _peer(0x53);
      for (final (device, timestamp) in [(first, 1), (second, 2)]) {
        h.messaging.onP2PEndpoints!(
          peer,
          jsonEncode({
            'v': 1,
            'ts': timestamp,
            'd': device.hex,
            'e': [_inviteUri(0x51)],
          }),
        );
        await pumpEventQueue();
      }

      final wakes = <(NodeId, NodeId?)>[];
      h.svc.onDirectSessionUp = (peer) =>
          wakes.add((peer, h.svc.routeFor(peer)));
      h.admittedDevices.addAll([peer.hex, first.hex]);
      await h.svc.warmForMessaging(peer);
      expect(h.svc.routeFor(peer), first);
      expect(wakes, [(peer, first)]);

      h.admittedDevices
        ..remove(first.hex)
        ..add(second.hex);
      h.now = h.now.add(const Duration(seconds: 25));
      await h.svc.warmForMessaging(peer);
      expect(h.svc.routeFor(peer), second);
      expect(wakes, [(peer, first), (peer, second)]);

      h.now = h.now.add(const Duration(minutes: 3));
      await h.svc.warmForMessaging(peer);
      expect(wakes, [(peer, first), (peer, second)]);

      h.messagingAllows = false;
      h.admittedDevices
        ..remove(second.hex)
        ..add(first.hex);
      h.now = h.now.add(const Duration(seconds: 25));
      await h.svc.warmForMessaging(peer);
      expect(wakes, [(peer, first), (peer, second)]);
    },
  );

  test(
    'an unavailable admission lookup preserves the last observed route',
    () async {
      final h = _Harness()
        ..messagingAllows = true
        ..admitted = true;
      addTearDown(h.svc.dispose);
      final peer = _peer(0x51), device = _peer(0x52);
      h.messaging.onP2PEndpoints!(
        peer,
        jsonEncode({
          'v': 1,
          'ts': 1,
          'd': device.hex,
          'e': [_inviteUri(0x51)],
        }),
      );
      await pumpEventQueue();
      await h.svc.warmForMessaging(peer);
      expect(h.svc.routeFor(peer), device);
      final offers = h.messaging.sentEndpoints.length;

      h.admissionHandler = () async =>
          throw StateError('admission read failed');
      h.now = h.now.add(const Duration(seconds: 25));
      await h.svc.warmForMessaging(peer);
      expect(h.svc.routeFor(peer), device);
      expect(h.messaging.sentEndpoints, hasLength(offers));

      // The device check and identity lookup can succeed before a later,
      // per-device read inside route selection fails.
      var reads = 0;
      h.admissionHandler = () async {
        if (++reads <= 2) return true;
        throw StateError('route selection read failed');
      };
      h.now = h.now.add(const Duration(minutes: 3));
      await h.svc.warmForMessaging(peer);
      expect(reads, 3);
      expect(h.svc.routeFor(peer), device);
      expect(h.messaging.sentEndpoints, hasLength(offers));
    },
  );

  test('a ladder that FAILS leaves the backoff alone', () async {
    // The control. Without it the guard above also passes for a warm that
    // rewinds on every attempt — which would turn a peer we genuinely cannot
    // reach into a re-drive every few seconds, forever.
    final h = _Harness()
      ..messagingAllows = true
      ..admitOnJoin = false;
    final woken = <String>[];
    h.svc.onDirectSessionUp = (peer) => woken.add(peer.hex);

    await h.svc.warmForMessaging(_peer(0x32));

    expect(
      woken,
      isEmpty,
      reason:
          'no route came up, so the backoff is doing its job and must not be '
          'rewound',
    );
  });

  test('the ladder is throttled per peer, not run per frame', () async {
    final h = _Harness()..messagingAllows = true;
    final peer = _peer(0x24);
    await h.svc.warmForMessaging(peer);
    final afterFirst = h.messaging.sentEndpoints.length;
    expect(afterFirst, 1);

    // A conversation puts many frames through the same egress point.
    for (var i = 0; i < 5; i++) {
      await h.svc.warmForMessaging(peer);
    }
    expect(
      h.messaging.sentEndpoints,
      hasLength(afterFirst),
      reason:
          'every ack, receipt and message goes through the same call — the '
          'ladder must not follow each one',
    );

    // Past the window it may try again: a warm that found nothing should get
    // another go within the life of a conversation.
    h.now = h.now.add(const Duration(minutes: 3));
    await h.svc.warmForMessaging(peer);
    expect(h.messaging.sentEndpoints, hasLength(afterFirst + 1));
  });

  test('a different peer is not throttled by the first', () async {
    final h = _Harness()..messagingAllows = true;
    await h.svc.warmForMessaging(_peer(0x25));
    await h.svc.warmForMessaging(_peer(0x26));
    expect(h.messaging.sentEndpoints, hasLength(2));
  });

  group('a node boot tells contacts where we moved to', () {
    // A reboot never comes back on the same port — `_teardownRealStack`
    // alternates the listen offset on purpose — so every peer's cached
    // endpoint for us is wrong the moment we return. Nothing else says so:
    // warmForMessaging returns early while ANY live session exists (the relay
    // one does), and the call path only reshares once a call is already being
    // placed, which is too late to help it.
    test('every accepted contact is told, past the share throttle', () async {
      final h = _Harness();
      h.accepted = [_peer(1), _peer(2), _peer(3)];
      // Pretend we already shared with one of them a moment ago: the throttle
      // must not silence the announce, because the address really changed.
      await h.svc.maybeShare(_peer(2));
      h.messaging.sentEndpoints.clear();

      await h.svc.announceLocalEndpoints();

      expect(
        h.messaging.sentEndpoints.map((e) => e.$1).toSet(),
        {_peer(1), _peer(2), _peer(3)},
        reason: 'a throttled contact still has a stale address for us',
      );
      // And each asks for theirs back — their view of us is symmetric.
      for (final (_, body) in h.messaging.sentEndpoints) {
        expect((jsonDecode(body) as Map)['r'], 1);
      }
    });

    test('a replacement service reuses the same boot announcement', () async {
      final peer = _peer(1);
      final boot = Object();
      final first = _Harness(nodeBoot: boot)..accepted = [peer];
      final replacement = _Harness(nodeBoot: boot)..accepted = [peer];
      final entered = Completer<void>();
      final sent = Completer<bool>();
      first.messaging.acceptEndpointShare = () {
        entered.complete();
        return sent.future;
      };

      final announce = first.svc.announceLocalEndpoints();
      await entered.future;
      first.svc.dispose();
      final duplicate = replacement.svc.announceLocalEndpoints();
      await Future<void>.delayed(Duration.zero);
      expect(replacement.messaging.sentEndpoints, isEmpty);
      sent.complete(true);
      await Future.wait([announce, duplicate]);

      expect(first.messaging.sentEndpoints, hasLength(1));
      expect(replacement.messaging.sentEndpoints, isEmpty);
      await replacement.svc.maybeShare(peer, force: true, requestReshare: true);
      expect(replacement.messaging.sentEndpoints, hasLength(1));
    });

    test('startup chat warm-up reuses the boot endpoint offer', () async {
      final peer = _peer(1);
      final boot = Object();
      final announcer = _Harness(nodeBoot: boot)..accepted = [peer];
      await announcer.svc.announceLocalEndpoints();

      final chat = _Harness(nodeBoot: boot)..messagingAllows = true;
      var admissionReads = 0;
      chat.admissionHandler = () async => ++admissionReads > 2;
      await chat.svc.warmForMessaging(peer);
      await pumpEventQueue();

      expect(admissionReads, greaterThan(2));
      expect(announcer.messaging.sentEndpoints, hasLength(1));
      expect(chat.messaging.sentEndpoints, isEmpty);
    });

    test(
      'call recovery shares fresh endpoints after an automatic warmup',
      () async {
        final h = _Harness()..messagingAllows = true;
        var admissionReads = 0;
        h.admissionHandler = () async => ++admissionReads > 2;
        final contact = _peer(1);
        await h.svc.warmForMessaging(contact);
        expect(h.messaging.sentEndpoints, hasLength(1));

        h.admissionHandler = () async => false;
        await h.svc.ensureReady(contact, budget: Duration.zero);
        await pumpEventQueue(); // The advertisement no longer gates readiness.
        expect(h.messaging.sentEndpoints, hasLength(2));
      },
    );

    test(
      'a replacement retries when the old pipeline refused the share',
      () async {
        final peer = _peer(1);
        final boot = Object();
        final first = _Harness(nodeBoot: boot)..accepted = [peer];
        first.messaging.acceptEndpointShare = () async => false;
        await first.svc.announceLocalEndpoints();
        first.svc.dispose();

        final replacement = _Harness(nodeBoot: boot)..accepted = [peer];
        await replacement.svc.announceLocalEndpoints();
        expect(replacement.messaging.sentEndpoints, hasLength(1));
      },
    );

    test('a changed address or new node still announces immediately', () async {
      final peer = _peer(1);
      final boot = Object();
      final first = _Harness(nodeBoot: boot)..accepted = [peer];
      await first.svc.announceLocalEndpoints();
      first.svc.dispose();

      final moved = _Harness(nodeBoot: boot, addresses: ['192.168.1.70'])
        ..accepted = [peer];
      await moved.svc.announceLocalEndpoints();
      expect(moved.messaging.sentEndpoints, hasLength(1));

      final newNode = _Harness(nodeBoot: Object())..accepted = [peer];
      await newNode.svc.announceLocalEndpoints();
      expect(newNode.messaging.sentEndpoints, hasLength(1));
    });

    test('a loopback bind announces nothing', () async {
      final h = _Harness(lanListen: false);
      h.accepted = [_peer(1)];
      await h.svc.announceLocalEndpoints();
      expect(h.messaging.sentEndpoints, isEmpty);
    });

    test('a denied contact is not told', () async {
      final h = _Harness(allows: false);
      h.accepted = [_peer(1)];
      await h.svc.announceLocalEndpoints();
      expect(h.messaging.sentEndpoints, isEmpty);
    });

    test('the burst is bounded on a large roster', () async {
      final h = _Harness();
      h.accepted = [for (var i = 1; i <= 40; i++) _peer(i)];
      await h.svc.announceLocalEndpoints(max: 5);
      expect(h.messaging.sentEndpoints, hasLength(5));
    });

    // MY OWN DEVICES ARE NOT CONTACTS, so they were in no list here and the one
    // repair for a moved address skipped them. Measured on a two-device stand:
    // `announcing our endpoints to 1 contact(s)` on a device whose only other
    // party was its master, `knownPeerEndpoints: 0` in BOTH directions for the
    // life of the process, and every byte between the two devices taking the
    // mailbox at 30s to 2 minutes while both sat on one machine.
    test('my own devices are told too, not only contacts', () async {
      final h = _Harness();
      h.accepted = [_peer(1)];
      h.ownDeviceTargets = [_peer(9)];

      await h.svc.announceLocalEndpoints();

      expect(
        h.messaging.sentEndpoints.map((e) => e.$1).toSet(),
        {_peer(1), _peer(9)},
        reason: 'the sibling still holds a stale address for us',
      );
    });

    // CONTROL: one device named twice is one announce. The union is a union.
    test('a device that is also a contact is told once', () async {
      final h = _Harness();
      h.accepted = [_peer(9)];
      h.ownDeviceTargets = [_peer(9)];
      await h.svc.announceLocalEndpoints();
      expect(h.messaging.sentEndpoints, hasLength(1));
    });

    // CONTROL: failing to list my devices must not cost the contacts theirs.
    test('a device-list failure still announces to contacts', () async {
      final h = _Harness();
      h.accepted = [_peer(1)];
      h.ownDevicesError = StateError('group service gone');
      await h.svc.announceLocalEndpoints();
      expect(h.messaging.sentEndpoints.map((e) => e.$1), [_peer(1)]);
    });

    test('a storage failure is not fatal', () async {
      final h = _Harness();
      h.acceptedError = StateError('container closed');
      await h.svc.announceLocalEndpoints();
      expect(h.messaging.sentEndpoints, isEmpty);
    });
  });

  group('a replaced service stops sending (report18 XV18-M6)', () {
    // The provider builds ONE endpoint service, for the active identity's
    // messaging pipeline, and replaces it on an all-online switch. `dispose`
    // detached the inbound handler and nothing else, so the old instance kept
    // its ladder, its announce and its share — all sending on the pipeline it
    // captured (A's), while the policy closure it consults answers for
    // whoever is active NOW (B's).
    //
    // Sharing an endpoint hands over a real network address. "Only nodes I add
    // myself" is exactly the answer that must not be given on someone else's
    // behalf.

    test(
      'nothing is shared after dispose, however permissive the policy',
      () async {
        final h = _Harness();
        h.svc.dispose();
        // The switch: the identity that replaced ours allows everything.
        h.allows = true;
        h.messagingAllows = true;
        await h.svc.maybeShare(_peer(1), force: true);
        await h.svc.announceLocalEndpoints();
        await h.svc.warmForMessaging(_peer(2));
        expect(h.messaging.sentEndpoints, isEmpty);
        expect(h.joined, isEmpty);
        expect(
          h.policyReads,
          0,
          reason:
              'the disposed service still asked the policy — and what answers '
              'is the identity that replaced it',
        );
      },
    );

    test(
      'the ladder refuses rather than dialling for the new identity',
      () async {
        final h = _Harness();
        h.allows = true;
        h.svc.dispose();
        expect(await h.svc.ensureReady(_peer(1)), isFalse);
        expect(h.messaging.sentEndpoints, isEmpty);
        expect(h.joined, isEmpty);
        expect(h.punchCalls, isEmpty);
      },
    );

    test('a share already past the policy check does not go out', () async {
      // The window a flag checked only on entry would miss: the policy has
      // answered for the OLD identity, the mint is in flight, and the switch
      // lands before the frame is sent.
      final h = _Harness();
      h.allows = true;
      h.duringMint = () => h.svc.dispose();
      await h.svc.maybeShare(_peer(1), force: true);
      expect(
        h.messaging.sentEndpoints,
        isEmpty,
        reason:
            'the endpoints went out on the replaced pipeline after the '
            'identity had already changed',
      );
    });

    test('an undisposed service still does its job', () async {
      // Vacuity guard: every assertion above passes on a service that shares
      // nothing at all, so one of them has to be the other way round.
      final h = _Harness();
      h.allows = true;
      await h.svc.maybeShare(_peer(1), force: true);
      expect(h.messaging.sentEndpoints, isNotEmpty);
      expect(h.policyReads, greaterThan(0));
    });
  });
}
