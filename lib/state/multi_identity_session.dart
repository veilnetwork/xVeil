import 'dart:io';
import '../data/serve_source.dart';
// Clean public param names are worth more than initializing-formal terseness
// for this small orchestration constructor.
// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:typed_data';

import '../core/error_journal.dart';
import '../core/boot_session_clock.dart';
import '../data/node/bundled_seeds.dart'
    show IdentityPeers, kBundledSeedsDefault;
import '../data/node/bundled_seeds_prefs.dart' show planIdentitySeeds;
import '../data/node/embedded_node.dart'
    show BootstrapPeerCfg, EmbeddedNodeController;
import '../data/node/proxy_routing.dart';
import '../data/storage/hidden_volume_storage.dart';
import '../data/storage/managed_identity_catalog.dart';
import '../data/storage/managed_identity_storage.dart';
import '../data/storage/multi_space_store.dart';
import '../data/storage/storage.dart';
import '../data/transport/veil_transport.dart';
import '../data/veil_stack.dart';
import '../domain/chat.dart';
import '../domain/p2p_policy.dart';
import '../domain/peer_authorization.dart';
import '../domain/roster.dart';
import '../domain/storage_locator.dart';
import '../domain/storage_setup.dart';
import '../domain/storage_initialization.dart';
import '../data/transport/veil_flutter_transport.dart';
import 'identity_mailbox.dart';
import 'messaging.dart';
import '../domain/verified_device_contact.dart' show policyContactFor;
import 'ratchet_persistence.dart' show ratchetPersistenceFor;
import 'package:xveil/core/log.dart';

/// One identity's boot plan in an "all identities online" session: which hosted
/// space it uses, and the ephemeral runtime endpoints (a runtime BASE to create
/// its own directory under + a distinct listen port so the N nodes don't
/// collide) and routing mode.
class IdentityBootSpec {
  const IdentityBootSpec({
    required this.label,
    required this.spaceId,
    required this.runtimeBase,
    required this.listenPort,
    required this.anonymous,
    this.lanListen = false,
    this.useBundledSeeds = kBundledSeedsDefault,
    this.meetingPoints,
    this.meetingPolicy,
    this.bootstrapPeers = const [],
    this.obfs4Psk,
    this.udpReflectors = const [],
    this.lazyMining = false,
    this.proxy = ProxyRouting.disabled,
  });

  final String label;
  final int spaceId;

  /// Where this identity's node CREATES its runtime directory. Not a directory
  /// it may own — see [RealVeilStack.startDeniable].
  final String runtimeBase;
  final int listenPort;
  final bool anonymous;

  /// Whether THIS identity's node listener may bind beyond loopback, read from
  /// its own space like every other per-identity answer here.
  ///
  /// It was not passed at all, so every always-online node took the `false`
  /// default and bound loopback. A node on loopback shares no dialable
  /// endpoint and cannot be reached by one, so the direct route could not be
  /// established in either direction for anybody running all-online — the
  /// ladder ran, dialled, punched, and had nothing to connect to.
  ///
  /// Per identity, for the reason the seed answer is: one session-wide answer
  /// would hand an identity whose owner denied P2P a listener on the LAN
  /// because another identity in the same container allows it.
  final bool lanListen;

  /// THIS identity's answer to the shared-seed question, read from its own
  /// space — not the session's, and not the profile's.
  ///
  /// Per spec, because it has to be: with several identities online at once a
  /// single session-wide answer was resolved once and handed to every node, so
  /// two identities could not disagree and the last write won for all of them.
  /// It decides `builtin_seed_policy` in the composed config, which is the half
  /// [bootstrapPeers] cannot express — an empty list alone is the condition
  /// under which veil dials its compiled-in seeds anyway.
  final bool useBundledSeeds;

  /// Which meeting points this identity uses, or `null` for veil's default —
  /// all of them. Per identity, like the answer above.
  final List<String>? meetingPoints;

  /// When this identity uses them, or `null` for veil's default.
  final String? meetingPolicy;

  /// Built from [useBundledSeeds], per identity — a refuser's spec never holds
  /// the shared descriptors at all, so nothing downstream has an address it
  /// could decide to fall back to.
  final List<BootstrapPeerCfg> bootstrapPeers;

  /// Session-wide node config the all-online boot must apply per identity, in
  /// lockstep with the single-identity path — without these an always-online
  /// node booted with NO obfs4 PSK (so it could not join the obfs4-protected
  /// production network), no lazy-mining setting, and no traffic routing.
  final String? obfs4Psk;
  final List<String> udpReflectors;
  final bool lazyMining;
  final ProxyRouting proxy;
}

/// No peer list at all — the default for a session nobody handed one to (tests,
/// and any build with neither operator peers nor bundled seeds). Deliberately
/// not "the shared list": a default that hands out addresses is how one
/// identity's answer reached another's node.
List<BootstrapPeerCfg> _noPeers(bool useBundledSeeds) =>
    const <BootstrapPeerCfg>[];

/// A booted identity node: its overlay [transport] (drives that identity's
/// messaging), the optional [stack] (for its invite/status — null in tests),
/// and a [dispose] to tear it down. Decouples the session from the concrete
/// (native) [RealVeilStack] so the orchestration is unit-testable.
class IdentityNode {
  const IdentityNode({
    required this.transport,
    required this.dispose,
    this.stack,
  });

  final VeilTransport transport;
  final Future<void> Function() dispose;
  final RealVeilStack? stack;
}

/// This identity's storage view over the already-open space, by space id.
///
/// The plan needs it because the shared-seed answer lives in the SPACE: the
/// storage exists as soon as the space is open, which is before any node boots,
/// so the peer list can be built per identity rather than handed down whole.
/// The session hands over its own cache, so the view the plan reads is the very
/// one the boot then uses.
typedef IdentityStorage = Storage Function(int spaceId);

typedef IdentityEntryOpener = Future<int> Function(RosterEntry entry);

/// A session owns this storage before starting its async open. The separate
/// vacuum capability preserves native post-unlock deletion cleanup without
/// exposing backend handles or routing managed IDs through the hidden backing.
typedef ManagedIdentityHost = ({
  Storage storage,
  Future<void> Function() vacuum,
});
typedef ManagedIdentityHostFactory =
    ManagedIdentityHost Function(ManagedStorageLocator locator);

ManagedIdentityHostFactory? _managedFactory(String? profileDirectory) {
  if (profileDirectory == null) return null;
  return (locator) {
    final binding = ManagedIdentityStorage.existing(
      profileDirectory: profileDirectory,
      entry: ManagedIdentityEntry.fromLocator(locator),
    );
    return (storage: binding.storage, vacuum: binding.scrub);
  };
}

void _validateRoster(List<RosterEntry> roster) {
  final labels = <String>{};
  final managed = <ManagedIdentityId>{};
  final legacy = <Uint8List>[];
  for (final entry in roster) {
    if (!labels.add(entry.label) || entry.spaceKeys.length != 64) {
      throw StateError('invalid or duplicate roster entry');
    }
    final locator = entry.storageLocator;
    if (locator is ManagedStorageLocator) {
      if (!managed.add(locator.id)) {
        throw StateError('duplicate managed identity in roster');
      }
    } else {
      for (final previous in legacy) {
        var difference = 0;
        for (var i = 0; i < 64; i++) {
          difference |= previous[i] ^ entry.spaceKeys[i];
        }
        if (difference == 0) {
          throw StateError('duplicate legacy space in roster');
        }
      }
      legacy.add(entry.spaceKeys);
    }
  }
}

/// Plan the boots for a whole roster over a shared [backing]: open each
/// identity's space (hosting it), read that identity's own shared-seed answer
/// out of it, and assign it a distinct runtime dir + listen port (offset by
/// index) so N nodes can run at once on one host. Pure aside from
/// `backing.openSpace` and that read, so it is unit-testable with a fake
/// backing.
///
/// [peersFor] BUILDS the list from each identity's answer instead of taking one
/// finished list for the session. That list used to be resolved once, from the
/// profile preference, and stamped onto every spec — so an identity that had
/// refused the shared seeds was handed them anyway whenever another identity in
/// the same session had not.
Future<List<IdentityBootSpec>> planIdentityBoots(
  List<RosterEntry> roster,
  AsyncMultiSpaceBacking backing, {
  required String runtimeDirBase,
  required int listenPortBase,
  required IdentityStorage storageFor,
  required IdentityPeers peersFor,
  IdentityEntryOpener? openEntry,
  String? obfs4Psk,
  List<String> udpReflectors = const [],
  bool lazyMining = false,
  ProxyRouting proxy = ProxyRouting.disabled,
}) async {
  _validateRoster(roster);
  if (openEntry == null &&
      roster.any((entry) => entry.storageLocator is ManagedStorageLocator)) {
    throw StateError('managed roster requires an explicit storage opener');
  }
  // Freeze the entire selection before the first await. A lock or roster edit
  // may wipe its borrowed buffers while an earlier entry is still opening.
  final selected = [
    for (final entry in roster)
      entry.copyWith(spaceKeys: Uint8List.fromList(entry.spaceKeys)),
  ];
  try {
    final out = <IdentityBootSpec>[];
    for (var i = 0; i < selected.length; i++) {
      final entry = selected[i];
      final spaceId = openEntry != null
          ? await openEntry(entry)
          : await backing.openSpace(entry.spaceKeys);
      final storage = storageFor(spaceId);
      // Common to legacy and enumerable members, including direct planners.
      // Do this before seed/P2P planning, which may persist migrated settings.
      if (masterSetupIsPending(
            await storage.getSetting(kPendingMasterSetupSetting),
          ) ||
          identitySetupIsPending(
            await storage.getSetting(kPendingIdentitySetupSetting),
          )) {
        throw StateError(
          'unfinished storage setup cannot enter network planning',
        );
      }
      final seeds = await planIdentitySeeds(
        storage: storage,
        peersFor: peersFor,
      );
      // THIS identity's P2P posture, from THIS identity's space — the same
      // question the one-active boot asks, asked the same way. An unreadable
      // setting denies: an open LAN port is not something to grant on a guess.
      bool lanListen;
      try {
        lanListen = lanListenAllowed(
          storedPolicy: await storage.getSetting(kP2PGlobalPolicySettingKey),
          readFailed: false,
        );
      } catch (_) {
        lanListen = lanListenAllowed(storedPolicy: null, readFailed: true);
      }
      out.add(
        IdentityBootSpec(
          label: entry.label,
          spaceId: spaceId,
          lanListen: lanListen,
          useBundledSeeds: seeds.useBundledSeeds,
          meetingPoints: seeds.meetingPoints,
          meetingPolicy: seeds.meetingPolicy,
          bootstrapPeers: seeds.bootstrapPeers,
          obfs4Psk: obfs4Psk,
          udpReflectors: udpReflectors,
          lazyMining: lazyMining,
          proxy: proxy,
          // Deniability: the runtime dir name must NOT be the human-readable
          // label — a device seized while running would otherwise read identity
          // names straight off the filesystem. Every node now creates its own
          // randomly-named directory under this shared base, which is opaque AND
          // unstable across runs; the hash of the label this used to interpose
          // was opaque but the SAME every time, so leftovers from a crash
          // correlated one run's identities with the next one's. The directory is
          // released on teardown ([RealVeilStack.dispose]), so nothing survives
          // at rest either way.
          runtimeBase: runtimeDirBase,
          // Offset by 1 so all-online nodes never reuse [listenPortBase] — the
          // port a just-stopped one-active node held, whose lingering teardown
          // would otherwise stall the first identity's bind for ~90s.
          listenPort: listenPortBase + 1 + i,
          anonymous: entry.anonymous,
        ),
      );
    }
    return out;
  } finally {
    for (final entry in selected) {
      entry.spaceKeys.fillRange(0, entry.spaceKeys.length, 0);
    }
  }
}

/// Boots an [IdentityNode] from [storage] for one [spec] — defaults to the real
/// deniable boot; injectable so the orchestration can be tested without a node.
typedef IdentityNodeBoot =
    Future<IdentityNode> Function(IdentityBootSpec spec, Storage storage);

Future<IdentityNode> _realBoot(IdentityBootSpec spec, Storage storage) async {
  final stack = await RealVeilStack.startDeniable(
    storage: storage,
    runtimeDirBase: spec.runtimeBase,
    listenPort: spec.listenPort,
    // A debug-hook build also enables native metrics. The single-node default
    // is process-wide: reusing it here makes the second node's apply-config
    // fail even though its own QUIC listener is free. Keep metrics available
    // on distinct OS-assigned loopback ports for every hosted node.
    debugMetricsPort: 0,
    anonymous: spec.anonymous,
    lanListen: spec.lanListen,
    lazyMining: spec.lazyMining,
    // Same split as the single-identity path: keep explicit peers out of the
    // reload config (Android ENOENT), then activate them through IPC.
    bootstrapPeers: const <BootstrapPeerCfg>[],
    runtimeBootstrapPeers: spec.bootstrapPeers,
    udpReflectors: spec.udpReflectors,
    obfs4Psk: spec.obfs4Psk,
    proxy: spec.proxy,
    // Already resolved from THIS identity's space when the plan was made, over
    // the same storage view. Passed rather than re-read so the policy line and
    // the peer list above cannot come from two different answers.
    useBundledSeeds: spec.useBundledSeeds,
    meetingPoints: spec.meetingPoints,
    meetingPolicy: spec.meetingPolicy,
  );
  return IdentityNode(
    transport: stack.transport,
    stack: stack,
    dispose: stack.dispose,
  );
}

/// Runs ALL of a master's identities at once. Legacy spaces share one
/// [MultiSpaceBacking] (one container/lock); visible identities own independent
/// worker stores selected by their roster locators. Each identity's veil node runs
/// simultaneously (own port + runtime dir), AND it has its own
/// [MessagingService] wired to its node's transport + its storage — so EVERY
/// identity receives and persists messages concurrently, not just the active
/// one. The "active" identity is merely the one the UI shows; switching changes
/// the view without stopping any node, so nothing goes offline.
///
/// Trades anonymity for availability — co-located always-on nodes can be
/// correlated by an observer. Opt-in only; mark sensitive identities `anonymous`
/// to route them over onion and keep them uncorrelated even when always-on.
class MultiIdentitySession {
  MultiIdentitySession(
    this._backing, {
    required String runtimeDirBase,
    required int listenPortBase,
    Directory? blobRoot,
    String? managedProfileDirectory,
    ManagedIdentityHostFactory? managedStorageFactory,
    Duration bootTimeout = _defaultBootTimeout,
    Duration disposeBudget = _defaultDisposeBudget,
    IdentityPeers peersFor = _noPeers,
    String? obfs4Psk,
    List<String> udpReflectors = const [],
    bool lazyMining = false,
    ProxyRouting proxy = ProxyRouting.disabled,
    IdentityNodeBoot boot = _realBoot,
  }) : _runtimeDirBase = runtimeDirBase,
       _listenPortBase = listenPortBase,
       _blobRoot = blobRoot,
       _managedStorageFactory =
           managedStorageFactory ?? _managedFactory(managedProfileDirectory),
       _bootTimeout = bootTimeout,
       _disposeBudget = disposeBudget,
       _peersFor = peersFor,
       _obfs4Psk = obfs4Psk,
       _udpReflectors = udpReflectors,
       _lazyMining = lazyMining,
       _proxy = proxy,
       _boot = boot;

  final AsyncMultiSpaceBacking _backing;

  /// The shared large-file tier, or null when this build has none.
  ///
  /// All-online storages were built WITHOUT it (audit XV-02): only the
  /// single-space boot ever called `useOnDiskTier`, so switching modes made
  /// already-stored large files read as missing, and new ones fell back into
  /// the volume index — whose ceiling the code itself warns about.
  ///
  /// Every space gets the SAME directory, deliberately. A directory per space
  /// would publish how many hidden spaces the container holds, right next to
  /// it — the fingerprint class hidden-volume removed from the cleartext header
  /// in v3. Ownership is resolved inside each space instead: `eraseSpace`
  /// deletes only the blob names its own volume names (XV-01).
  final Directory? _blobRoot;
  final ManagedIdentityHostFactory? _managedStorageFactory;
  final _managedOwners = <int, ManagedIdentityHost>{};
  int _nextManagedId = -1;
  bool _bootStarted = false;
  bool _stopping = false;
  Future<void>? _bootInFlight;
  Future<void>? _disposeInFlight;

  final String _runtimeDirBase;
  final int _listenPortBase;

  /// Builds one identity's peer list from ITS answer. A finished list would be
  /// the defect: it can only be built once, from one answer, for everybody.
  final IdentityPeers _peersFor;

  /// Session-wide node config applied to every always-online node, kept in
  /// lockstep with the single-identity boot (obfs4 PSK to join the network,
  /// lazy-mining setting, traffic routing).
  final String? _obfs4Psk;
  final List<String> _udpReflectors;
  final bool _lazyMining;
  final ProxyRouting _proxy;
  final IdentityNodeBoot _boot;

  /// Per-identity node-boot ceiling (mining a fresh identity can take a few
  /// seconds; the deferred admin-connect retries up to ~90s, so cap well under
  /// that to fail fast on a stuck bind).
  /// Per-identity node-boot ceiling. Overridable so a test can exercise the
  /// LATE-arrival path without waiting three quarters of a minute for it.
  static const _defaultBootTimeout = Duration(seconds: 45);

  /// Per-element teardown deadline — see [disposeAll] for why one exists.
  static const _defaultDisposeBudget = Duration(seconds: 10);
  final Duration _bootTimeout;

  final _storages = <String, Storage>{};
  final _nodes = <String, IdentityNode>{};
  final _mailboxes = <String, IdentityMailbox>{};
  final _messaging = <String, MessagingService>{};
  // Keep the cause for the active view, not a global boot status that can
  // accidentally describe another identity. These errors are session-local.
  final _bootFailures = <String, Object>{};
  // A timeout ends the wait, not this operation's lifetime. Keep the original
  // future, including a failure, so another disposal cannot invent completion
  // or replay a partially consumed native stop. Failed opaque disposers require
  // process restart; pending work may still prove completion on a later check.
  final _retiringTeardowns = Map<Object, Future<void>>.identity();
  final _lateBoots = <Future<void>, String>{};

  Future<void> _stopIdentityNode(IdentityNode node) async {
    await node.dispose();
    final controller = node.stack?.controller;
    if (controller is EmbeddedNodeController &&
        controller.lastStopWasAbandoned) {
      throw StateError('native node stop was not confirmed');
    }
  }

  Future<bool> _disposeRetained(
    Object owner,
    String what,
    Future<void> Function() dispose,
  ) async {
    final work = _retiringTeardowns.putIfAbsent(
      owner,
      () => Future<void>.sync(dispose),
    );
    if (!await _bounded(what, () => work)) return false;
    _retiringTeardowns.remove(owner);
    return true;
  }

  /// The shared-seed answer each identity's node was actually booted with,
  /// resolved from that identity's own space.
  ///
  /// Kept so the UI can follow a switch without re-reading the container: the
  /// screens render the live value, and leaving it on the previously shown
  /// identity's answer is the same misstatement the per-space answer exists to
  /// end. Null for an identity this session never planned.
  final _bundledSeeds = <String, bool>{};
  bool? usesBundledSeeds(String label) => _bundledSeeds[label];

  List<String> get labels => _storages.keys.toList(growable: false);
  Storage? storageFor(String label) => _storages[label];
  Object? bootFailureFor(String label) => _bootFailures[label];
  RealVeilStack? stackFor(String label) =>
      _bootFailures.containsKey(label) ? null : _nodes[label]?.stack;
  MessagingService? messagingFor(String label) =>
      _bootFailures.containsKey(label) ? null : _messaging[label];

  /// Open every identity's space over the shared backing, boot its node, and
  /// wire its own messaging pipeline (transport + storage) so it receives
  /// concurrently. Best-effort per identity: a boot failure logs and skips that
  /// identity's node/messaging but keeps its storage view hosted.
  Future<void> bootAll(List<RosterEntry> roster) async {
    if (_bootStarted || _stopping) {
      throw StateError('identity session already started or stopping');
    }
    _validateRoster(roster);
    if (_managedStorageFactory == null &&
        roster.any((entry) => entry.storageLocator is ManagedStorageLocator)) {
      throw StateError('managed roster requires an admitted profile');
    }
    _bootStarted = true;
    _containerLockReleased = false;
    final finished = Completer<void>();
    _bootInFlight = finished.future;
    try {
      await _bootAllOwned(roster);
    } finally {
      _bootInFlight = null;
      finished.complete();
    }
  }

  Future<void> _bootAllOwned(List<RosterEntry> roster) async {
    // One view per space, made where the space is opened and reused by the boot.
    //
    // The plan needs it: an identity's shared-seed answer lives in ITS space,
    // and the answer decides the peer list its node is composed with. Building
    // the view here — rather than after planning, as the loop used to — is what
    // makes "before its node boots" true, and hands the plan and the boot the
    // SAME handle, so a migration written during the plan is visible to the boot.
    final views = <int, Storage>{};
    Storage viewOf(int spaceId) => views.putIfAbsent(spaceId, () {
      // Each identity's storage view routes its ops to the shared backing's
      // worker isolate (off the UI thread) via AsyncMultiSpaceKvLogStore.
      final storage = HiddenVolumeStorage.fromAsyncStore(
        AsyncMultiSpaceKvLogStore(_backing, spaceId),
      );
      // Same tier the single-space boot uses — without it this identity cannot
      // read the large files it already stored (XV-02).
      final blobRoot = _blobRoot;
      if (blobRoot != null) storage.useOnDiskTier(blobRoot);
      return storage;
    });
    Future<int> openEntry(RosterEntry entry) async {
      if (_stopping) throw StateError('identity session is stopping');
      final locator = entry.storageLocator;
      if (locator is LegacyStorageLocator) {
        final id = await _backing.openSpace(entry.spaceKeys);
        if (id < 0) throw StateError('invalid legacy space handle');
        if (_stopping) throw StateError('identity session is stopping');
        return id;
      }
      final id = _nextManagedId--;
      final host = _managedStorageFactory!(locator as ManagedStorageLocator);
      // Retain before awaiting: even a preparation failure can own a worker
      // whose close must be retried. A failed plan must not lose that owner.
      _managedOwners[id] = host;
      views[id] = host.storage;
      if (!await host.storage.openWithKeys(entry.spaceKeys)) {
        throw StateError('managed roster credential refused');
      }
      if (_stopping) throw StateError('identity session is stopping');
      // A visible catalog entry is not proof of completed onboarding. Never
      // bootstrap a fresh network identity from an incomplete managed store.
      if (await host.storage.loadProfile() == null) {
        throw StateError('managed identity profile is incomplete');
      }
      if (_stopping) throw StateError('identity session is stopping');
      return id;
    }

    final specs = await planIdentityBoots(
      roster,
      _backing,
      runtimeDirBase: _runtimeDirBase,
      listenPortBase: _listenPortBase,
      storageFor: viewOf,
      openEntry: openEntry,
      peersFor: _peersFor,
      obfs4Psk: _obfs4Psk,
      udpReflectors: _udpReflectors,
      lazyMining: _lazyMining,
      proxy: _proxy,
    );
    for (final spec in specs) {
      if (_stopping) throw StateError('identity session is stopping');
      final storage = viewOf(spec.spaceId);
      _storages[spec.label] = storage;
      _bundledSeeds[spec.label] = spec.useBundledSeeds;
      await _startPipeline(spec, storage);
      if (_bootFailures.containsKey(spec.label)) _failedSpecs.add(spec);
    }
    await _vacuumOpenedSpaces(specs);
  }

  final _failedSpecs = <IdentityBootSpec>[];
  final _retryTimers = <String, Timer>{};
  final _retryWork = <String, Future<void>>{};
  bool _recoveryStarted = false;

  /// Start only after the session is published. No new opener may compete
  /// with a late arrival, a failed disposer or a partially started pipeline.
  void startRecovery(
    void Function(String label) recovered, {
    Duration initialDelay = const Duration(seconds: 3),
  }) {
    if (_recoveryStarted || _stopping) return;
    _recoveryStarted = true;
    void schedule(IdentityBootSpec spec, Duration delay) {
      final label = spec.label;
      final failure = _bootFailures[label];
      if (_stopping || _nodes.containsKey(label) ||
          !(failure is TimeoutException ||
              failure is SocketException ||
              (failure is StateError &&
                  failure.message.startsWith('deniable node did not connect:')))) {
        return;
      }
      _retryTimers[label] = Timer(delay, () {
        _retryTimers.remove(label);
        if (_stopping) return;
        final work = _retryPipeline(spec);
        _retryWork[label] = work;
        unawaited(work.then((_) {
          _retryWork.remove(label);
          if (_stopping) return;
          if (!_bootFailures.containsKey(label)) {
            recovered(label);
          } else {
            final next = delay * 2;
            const cap = Duration(minutes: 2);
            schedule(spec, next > cap ? cap : next);
          }
        }, onError: (Object error, StackTrace stack) {
          _retryWork.remove(label);
          // An unconfirmed stop is retained in _lateBoots for disposal.
          errorJournal.record(
            kind: 'identity-retry', error: error, stack: stack,
            atMs: DateTime.now().millisecondsSinceEpoch,
          );
        }));
      });
    }
    for (final spec in _failedSpecs) {
      schedule(spec, initialDelay);
    }
  }

  Future<void> _retryPipeline(IdentityBootSpec spec) async {
    for (final entry in _lateBoots.entries.toList()) {
      if (entry.value != spec.label) continue;
      await entry.key;
      _lateBoots.remove(entry.key);
    }
    if (_stopping) return;
    await _startPipeline(spec, _storages[spec.label]!);
  }

  Future<void> _startPipeline(IdentityBootSpec spec, Storage storage) async {
    try {
      // Bound the boot: a node that can't bind its port (e.g. one just freed
      // by a previous mode) otherwise retries the admin-connect for ~90s and
      // would hang the whole unlock. On timeout we skip it (best-effort).
      //
      // `Future.timeout` abandons the WAIT, not the WORK (audit XV-05): the
      // boot keeps running, and a node that finishes late used to land
      // nowhere — not in `_nodes`, so `disposeAll` never stopped it. It kept
      // its port, its sockets and its network presence for the life of the
      // process, invisible to the only code that could shut it down.
      //
      // The boot future is therefore tracked, and a late arrival is stopped
      // rather than dropped. The `whenComplete` runs on the ORIGINAL future,
      // so it fires for the late case too.
      final booting = _boot(spec, storage);
      final IdentityNode node;
      try {
        node = await booting.timeout(_bootTimeout);
      } on TimeoutException {
        // The boot is still running and we are no longer waiting for it.
        // Attach the reaper HERE, not before the await: registered up front
        // it fires ahead of the success continuation and disposes a node we
        // actually wanted.
        final reaped = booting.then<void>(
          _stopIdentityNode,
          // A failed opener acquired no published node; successful openers
          // must instead prove their actual disposal completed.
          onError: (Object _, StackTrace _) {},
        );
        _lateBoots[reaped] = spec.label;
        // Observe failure immediately even if the user has not locked yet.
        // Retain its original outcome for the next disposal admission check.
        unawaited(
          reaped.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
        );
        rethrow;
      }
      _nodes[spec.label] = node;
      if (_stopping) return;
      late final MessagingService messaging;
      final Object? authority = node.stack?.ratchetState;
      messaging = MessagingService(
        node.transport,
        storage,
        downloadBootClock: discoverBootSessionClock,
        deviceAuthorization: authority is PeerDeviceAuthorizationHandle
            ? authority
            : null,
        anonymous: spec.anonymous,
        streamRangeParallelism: xveilConfiguredStreamRangeParallelism(),
        streamRangeEnabled: xveilConfiguredStreamRangeEnabled(),
        p2pStreamAllowed: (peer) async {
          // A direct stream names the authenticated physical device.
          // Resolve it only through THIS identity's proven mapping;
          // the device itself is normally not a contact row.
          final contact = await policyContactFor(
            peer,
            getContact: storage.getContact,
            identityOfDevice: messaging.identityOfDevice,
            deviceProofAllowed: messaging.deviceProofAllowed,
          );
          final global = p2pGlobalPolicyFromName(
            await storage.getSetting(kP2PGlobalPolicySettingKey),
          );
          return p2pPolicyAllows(
            global: global,
            override: contact?.p2pOverride ?? kDefaultContactP2POverride,
            contactKnown: contact != null,
            contactAccepted: contact?.status == ContactStatus.accepted,
            contactBlocked: contact?.status == ContactStatus.blocked,
            localAnonymous: spec.anonymous,
          );
        },
      );
      // Keep ownership even if configuring or starting this service throws.
      // It must still be stopped on teardown, but never published live.
      _messaging[spec.label] = messaging;
      messaging
        ..sourceOpener =
            veilSourceOpener // DURABLE offers: re-open by path
        // Per identity, over THIS identity's own storage and its own
        // node. Sharing either would put one identity's chain keys in
        // another's container, which is the whole thing separate spaces
        // exist to prevent.
        ..ratchet = ratchetPersistenceFor(node.stack, storage)
        ..start();
      final transport = node.transport;
      if (transport is MailboxTransport) {
        final mailbox = IdentityMailbox(
          messaging,
          transport,
          storage,
          mailboxRelayCandidates(spec.bootstrapPeers),
        );
        _mailboxes[spec.label] = mailbox;
        final controller = node.stack?.controller;
        if (controller != null) mailbox.follow(controller.status());
      }
      _bootFailures.remove(spec.label);
    } catch (error, stack) {
      // Node didn't come up — keep the storage view so the UI shows history;
      // this identity just can't send/receive live until re-booted. Record
      // the actual failure without exporting the identity label or text.
      _bootFailures[spec.label] = error;
      errorJournal.record(
        kind: 'all-online-node-start',
        error: error,
        stack: stack,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      devLog(() => 'xVeil[all-online]: node boot failed: $error\n$stack');
    }
  }

  /// Erase what deletion only unlinked, for every space this unlock opened.
  ///
  /// The constant-time open used to do this inline, and that leaked: the scrub's
  /// duration depends on the space's history, so a real space took measurably
  /// longer to open than a decoy, and the equalized scan that hides which
  /// password was right stopped hiding it (audit HV-02).
  ///
  /// So it runs HERE instead — after every node has booted, well past the point
  /// where any timing still attaches to the unlock decision. It is not optional
  /// work: skip it and values a previous session deleted stay decryptable to
  /// anyone who later obtains the password and an old snapshot of the file.
  ///
  /// Best-effort per space, like the boot loop above: a scrub that faults must
  /// not cost the user the identities that opened fine.
  Future<void> _vacuumOpenedSpaces(List<IdentityBootSpec> specs) async {
    for (final spec in specs) {
      if (_stopping) return;
      try {
        final host = _managedOwners[spec.spaceId];
        if (host != null) {
          await host.vacuum();
        } else {
          try {
            final storage = _storages[spec.label];
            if (storage is HiddenVolumeStorage) {
              await storage.recoverPendingRemoteClear();
            }
          } finally {
            await _backing.vacuumOrphans(spec.spaceId);
          }
        }
      } catch (_) {
        /* the space is open and usable; the scrub retries next unlock */
      }
    }
  }

  /// Tear down all messaging pipelines and nodes, then release the shared lock.
  ///
  /// Best-effort and lock-release-unconditional (mirrors [bootAll]'s guarded
  /// loop): if one per-element teardown faults (an FFI close on an already-freed
  /// handle, a native stop panic), the remaining elements still dispose, the
  /// maps still clear, and — critically — `_backing.close()` still runs to
  /// release the shared container LOCK_EX. Without this guard a single throwing
  /// dispose aborted the whole chain, left the lock held, and wedged the next
  /// unlock.
  ///
  /// A dispose that never RETURNS costs exactly what a throwing one did, and
  /// only the throw was handled. Messaging teardown waits for the inbound lanes
  /// to go quiet, for native serve/pull streams to join, and for a last ratchet
  /// flush — all of which reach the node over IPC, and a node whose IPC is
  /// wedged makes every one of them wait forever. Nodes are disposed AFTER
  /// messaging, so the node then never stops, the lock is never released, and
  /// whatever asked for the teardown waits behind it: storage compaction sat on
  /// "opening the store" for half an hour with the repack not even begun, and
  /// lock/wipe take this same path.
  ///
  /// Each wait gets a deadline, while the original operation remains owned.
  /// Repeated disposal joins that same future, including a late boot's reaper.
  /// Shared backing release still runs after a timeout, but does not prove the
  /// network stopped. A failed opaque disposer is not replayed: it may already
  /// have consumed native handles. The controller retains that uncertainty and
  /// refuses new ownership until cleanup is confirmed or the process exits.
  final Duration _disposeBudget;

  /// Teardown steps still unconfirmed by the most recent [disposeAll].
  /// Repeating disposal joins pending work and retains failures; only a
  /// completed successful original disposer clears the corresponding entry.
  ///
  /// Abandoning is deliberate — a container that never unlocks again is worse
  /// than a straggler — but it is not free, and it used to be invisible outside
  /// a debug log. A node dispose that never returned left the node RUNNING:
  /// holding its sockets and its network identity, still reachable, while the
  /// handle was dropped from the maps here so nothing could even ask it to stop
  /// again. The caller says "locked" at that point, and locked is a claim about
  /// exactly this.
  ///
  /// Empty means every step finished. Non-empty is a fact whoever declares the
  /// session gone has to carry — see `AppController._teardownSession`.
  List<String> get abandonedTeardowns => List.unmodifiable(_abandoned);
  final List<String> _abandoned = [];

  /// Whether ALL storage locks were RELEASED, as opposed to attempted.
  ///
  /// The close is best-effort by design; what it must not be is invisible. A
  /// close that failed or ran out of time may leave a lock held, and every
  /// caller that goes on to declare the session gone — lock, wipe, start over
  /// — is making a claim about exactly this (report17 XV17-M14).
  bool get containerLockReleased => _containerLockReleased;
  bool _containerLockReleased = true;

  Future<bool> _bounded(String what, Future<void> Function() step) async {
    try {
      await step().timeout(_disposeBudget);
      return true;
    } on TimeoutException {
      _abandoned.add(what);
      devLog(
        () =>
            'xVeil[all-online]: $what did not finish in '
            '${_disposeBudget.inSeconds}s — abandoned so the rest of the '
            'teardown can still release the container lock',
      );
      return false;
    } catch (e) {
      // Recorded, not merely survived. A dispose that THREW left the same
      // thing running as one that timed out — a node with its sockets and its
      // network identity, with its handle already dropped from the maps here
      // — and only the timeout was carried out of this class
      // (report17 XV17-M14).
      _abandoned.add('$what failed: $e');
      devLog(() => 'xVeil[all-online]: $what failed: $e');
      return false;
    }
  }

  Future<void> disposeAll() {
    final pending = _disposeInFlight;
    if (pending != null) return pending;
    late final Future<void> result;
    result = _disposeOwned().whenComplete(() {
      if (identical(_disposeInFlight, result)) _disposeInFlight = null;
    });
    _disposeInFlight = result;
    return result;
  }

  Future<void> _disposeOwned() async {
    _stopping = true;
    for (final timer in _retryTimers.values) {
      timer.cancel();
    }
    _retryTimers.clear();
    _failedSpecs.clear();
    _abandoned.clear();
    _containerLockReleased = true;
    // Never close/dismiss a host while its asynchronous opener can still adopt
    // a new handle. Timeout retains ownership for a later disposal retry.
    final booting = _bootInFlight;
    if (booting != null &&
        !await _bounded('identity storage opening', () => booting)) {
      _containerLockReleased = false;
      return;
    }
    for (final entry in _retryWork.entries.toList()) {
      if (!await _bounded('retry shutdown (${entry.key})', () => entry.value)) {
        _containerLockReleased = false;
        return;
      }
    }
    for (final entry in _lateBoots.entries.toList()) {
      if (await _bounded(
        'late node disposal (${entry.value})',
        () => entry.key,
      )) {
        _lateBoots.remove(entry.key);
      }
    }
    for (final entry in _mailboxes.entries.toList()) {
      if (await _disposeRetained(
        entry.value,
        'mailbox dispose (${entry.key})',
        entry.value.dispose,
      )) {
        _mailboxes.remove(entry.key);
      }
    }
    for (final entry in _messaging.entries.toList()) {
      if (await _disposeRetained(
        entry.value,
        'messaging dispose (${entry.key})',
        entry.value.dispose,
      )) {
        _messaging.remove(entry.key);
      }
    }
    for (final entry in _nodes.entries.toList()) {
      if (await _disposeRetained(
        entry.value,
        'node dispose (${entry.key})',
        () => _stopIdentityNode(entry.value),
      )) {
        _nodes.remove(entry.key);
      }
    }
    _storages.clear();
    _bundledSeeds.clear();
    _bootFailures.clear();
    for (final entry in _managedOwners.entries.toList()) {
      if (await _bounded('managed storage close', entry.value.storage.close)) {
        _managedOwners.remove(entry.key);
      }
    }
    if (_managedOwners.isNotEmpty) _containerLockReleased = false;
    try {
      await _backing.close().timeout(_disposeBudget);
    } catch (e) {
      // Best-effort by design — one identity's failed teardown must not cost
      // the rest — but no longer SILENT: the backing now says when the
      // container's lock is still held (a worker that would not close in time,
      // or that died mid-close), and that is the fact behind every later
      // "correct password but won't unlock".
      _containerLockReleased = false;
      devLog(() => 'xVeil[all-online]: container lock release failed: $e');
    }
  }
}
