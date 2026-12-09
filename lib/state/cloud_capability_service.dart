import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:crypto/crypto.dart' as crypto;

import '../core/ids.dart';
import '../core/local_expiry_bound.dart';
import '../core/continuous_elapsed_clock.dart';
import '../core/boot_session_clock.dart';
import '../core/error_journal.dart';
import '../core/async_tasks.dart';
import '../core/async_read_scope.dart';
import '../core/log.dart';
import '../core/serve_admission.dart';
import '../data/storage/file_store.dart' show VerifiedFilePieceWrites;
import '../data/storage/storage.dart';
import '../data/transport/veil_flutter_transport.dart';
import '../domain/cloud.dart';
import '../domain/cloud_capability.dart';
import '../domain/content_manifest.dart';
import '../domain/data_transfer.dart' show ArchiveCloud;
import '../domain/device_sync.dart';
import 'cloud_folder_share.dart';
import 'group_service_providers.dart';
import 'providers.dart';
import 'app_controller.dart' show sessionWorkIdentityProvider;
import 'messaging_providers.dart';

/// Bridges the app [Storage] into the folder-share host's minimal read surface.
class _FolderShareStorageAdapter implements CloudFolderShareStorage {
  _FolderShareStorageAdapter(this._storage);
  final Storage _storage;
  @override
  Future<Uint8List?> readFileRange(String contentId, int offset, int length) =>
      _storage.readFileRange(contentId, offset, length);
}

/// Local hosting state only, not a remote reachability guarantee.
enum CloudShareHostingState { ready, pending, needsRefresh, expired }

/// Public handle to one hosted folder bearer share.
class CloudFolderShareInfo {
  const CloudFolderShareInfo({
    required this.shareId,
    required this.folderId,
    required this.folderName,
    required this.link,
    required this.listingRevision,
    required this.expiresAtMs,
    required this.hostingState,
  });
  final String shareId;
  final String folderId;
  final String folderName;
  final String link;
  final int listingRevision;
  final int expiresAtMs;
  final CloudShareHostingState hostingState;
}

/// The local withdrawal may be durable before old registry records have
/// been removed/reclaimed. Keep these outcomes distinct.
class CloudShareRevocationResult {
  const CloudShareRevocationResult({
    required this.revoked,
    this.cleanupPending = false,
  });

  final bool revoked;
  final bool cleanupPending;
}

abstract interface class CloudCapabilitySyncPort {
  NodeId get selfId;
  Stream<void> get changes;
  Future<List<NodeId>> members();
  Future<List<DeviceSyncRecord>> records();
  Future<bool> post(DeviceSyncEvent event);
  Future<void> close();
}

class GroupCloudCapabilitySyncPort implements CloudCapabilitySyncPort {
  GroupCloudCapabilitySyncPort(this._group) {
    _listener = () {
      if (!_changes.isClosed) _changes.add(null);
    };
    _group.changes.addListener(_listener);
  }
  final GroupService _group;
  final StreamController<void> _changes = StreamController.broadcast();
  late final void Function() _listener;
  @override
  NodeId get selfId => _group.selfId;
  @override
  Stream<void> get changes => _changes.stream;
  @override
  Future<List<NodeId>> members() => _group.deviceMembers();
  @override
  Future<List<DeviceSyncRecord>> records() => _group.deviceSyncRecords();
  @override
  Future<bool> post(DeviceSyncEvent event) => _group.postDeviceEvent(event);
  @override
  Future<void> close() async {
    _group.changes.removeListener(_listener);
    unawaited(_changes.close());
  }
}

abstract interface class CloudCapabilityEndpointPort {
  Uint8List get servicePublicKey;
  Uint8List get appId;
  int get endpointId;
  Stream<Uint8List> get messages;
  Future<void> sendAnonymous({
    required Uint8List servicePublicKey,
    required Uint8List targetAppId,
    required int targetEndpointId,
    required Uint8List data,
  });
  Future<void> close();
}

/// This device's provider slot within its own device group.
///
/// Every device of a sovereign identity derives the SAME hosting seed and
/// alias (they are a function of the shared secret, not of the device), so the
/// slot is the only thing that keeps two of them from registering as the same
/// provider. It is the device's index in the hex-sorted device list, which is
/// stable and needs no coordination: each device computes its own from the
/// group it already syncs.
///
/// The slot does NOT enter the onion identity — the service public key comes
/// from the seed alone and clients address a host by alias + endpointId — so a
/// non-zero slot stays reachable by every client.
///
/// Returns 0 when there is no device group (single-device identity, loopback
/// and test transports). Throws past [kCloudProviderSlotLimit] devices: beyond
/// that the registrations could not be told apart, so failing closed beats
/// silently colliding.
const int kCloudProviderSlotLimit = 8;

/// [selfId]'s index among the hex-sorted union of itself and [devices].
///
/// Kept separate from [cloudProviderSlot] so a caller holding a device list
/// (rather than a sync port) computes the SAME slot — two implementations of
/// this would be free to drift, and a drifted slot is a silent provider
/// collision.
int cloudProviderSlotFor(NodeId selfId, Iterable<NodeId> devices) {
  final byHex = <String>{selfId.hex};
  for (final device in devices) {
    byHex.add(device.hex);
  }
  final ordered = byHex.toList()..sort();
  final slot = ordered.indexOf(selfId.hex);
  if (slot < 0 || slot >= kCloudProviderSlotLimit) {
    throw StateError('capability provider device limit reached');
  }
  return slot;
}

Future<int> cloudProviderSlot(CloudCapabilitySyncPort? sync) async {
  if (sync == null) return 0;
  return cloudProviderSlotFor(sync.selfId, await sync.members());
}

abstract interface class CloudCapabilityNetworkPort {
  /// ONE introduction point per hosted endpoint.
  ///
  /// This used to describe an `extraProviderSlots` count for several
  /// introduction points to one node, and the layer below could not give it:
  /// the register call ZEROES the seed it is handed, so every call after the
  /// first asked for an all-zero identity, and the native side refuses one
  /// identity in a second slot regardless (report27 X37).
  Future<CloudCapabilityEndpointPort> host({
    required Uint8List identitySeed,
    required String alias,
    required int endpointId,
    required int providerSlot,
    bool transient = false,
  });

  /// The capability appId for [alias] WITHOUT hosting or registering
  /// anything. Used by a member content client to address a host whose alias
  /// it derives from the document's current epoch key.
  Future<Uint8List> capabilityAppId({
    required String alias,
    required int endpointId,
  });
}

class _ReturnSendOwner implements CloudCapabilityEndpointPort {
  _ReturnSendOwner(this.inner);
  final CloudCapabilityEndpointPort inner;
  final _pending = <Future<void>>{};
  bool get hasPending => _pending.isNotEmpty;
  Future<void> settle() => Future.wait(_pending.toList()).then((_) {});
  bool stalled = false;

  @override
  Uint8List get servicePublicKey => inner.servicePublicKey;
  @override
  Uint8List get appId => inner.appId;
  @override
  int get endpointId => inner.endpointId;
  @override
  Stream<Uint8List> get messages => inner.messages;
  @override
  Future<void> close() => inner.close();

  @override
  Future<void> sendAnonymous({
    required Uint8List servicePublicKey,
    required Uint8List targetAppId,
    required int targetEndpointId,
    required Uint8List data,
  }) async {
    if (stalled) {
      throw StateError('previous capability send is still pending');
    }
    final actual = Future<void>.sync(
      () => inner.sendAnonymous(
        servicePublicKey: servicePublicKey,
        targetAppId: targetAppId,
        targetEndpointId: targetEndpointId,
        data: data,
      ),
    );
    final settled = actual.then<void>((_) {}, onError: (Object _) {});
    _pending.add(settled);
    try {
      await actual;
    } finally {
      _pending.remove(settled);
    }
  }
}

/// Temporary return endpoints used by one identity's anonymous downloads.
/// Stopping responses interrupts waiting clients. Each transfer keeps the
/// endpoint alive until its send and subscription have settled.
class CloudCapabilityReturnEndpoints {
  final _responses = <StreamController<Uint8List>>{};
  bool _stopped = false;
  final _openingReads = AsyncReadScope();
  static const openTimeout = Duration(seconds: 30);
  static const closeTimeout = Duration(seconds: 2);
  static const retirementTimeout = Duration(seconds: 30);
  final _retired = <Future<void>>{};

  Object? _retirementError;
  StackTrace? _retirementStack;

  Future<void> drain() async {
    await Future.wait(_retired.toList());
    if (_retirementError case final error?) {
      Error.throwWithStackTrace(error, _retirementStack!);
    }
  }

  void stopReceiving() {
    _stopped = true;
    _openingReads.close();
    for (final responses in _responses) {
      unawaited(responses.close());
    }
  }

  void _requireReceiving() {
    if (_stopped) {
      throw StateError('the cloud service for this identity has been closed');
    }
  }

  Future<T> run<T>({
    required CloudCapabilityNetworkPort network,
    required int endpointId,
    required Uint8List Function(int) randomBytes,
    required Future<T> Function(
      CloudCapabilityEndpointPort endpoint,
      Stream<Uint8List> incoming,
    )
    read,
  }) async {
    _requireReceiving();
    if (_responses.length >= 8) {
      throw StateError('too many active or retiring capability downloads');
    }
    final seed = randomBytes(32);
    final alias = _base64(randomBytes(32));
    CloudCapabilityEndpointPort? endpoint;
    _ReturnSendOwner? sends;
    StreamSubscription<Uint8List>? subscription;
    final incoming = StreamController<Uint8List>.broadcast();
    _responses.add(incoming);
    var hostSettled = false;
    final opening =
        Future<CloudCapabilityEndpointPort>.sync(
              () => network.host(
                identitySeed: seed,
                alias: alias,
                endpointId: endpointId,
                providerSlot: 0,
                transient: true,
              ),
            )
            .then((value) {
              endpoint = value;
              return value;
            })
            .whenComplete(() => hostSettled = true);
    try {
      final active = await _openingReads.wait(
        opening,
        openTimeout,
        onClosed: () => throw StateError('cloud return endpoint retired'),
      );
      if (!seed.every((byte) => byte == 0)) {
        throw StateError('native return-service seed was not scrubbed');
      }
      _requireReceiving();
      subscription = active.messages.listen(
        (wire) {
          if (!incoming.isClosed) incoming.add(wire);
        },
        onError: (Object error, StackTrace stack) {
          if (!incoming.isClosed) incoming.addError(error, stack);
        },
        onDone: () => unawaited(incoming.close()),
      );
      sends = _ReturnSendOwner(active);
      return await read(sends, incoming.stream);
    } finally {
      Future<void> cleanup() async {
        // The native call owns the seed until registration actually settles.
        await opening.then<void>((_) {}, onError: (Object _, StackTrace _) {});
        seed.fillRange(0, seed.length, 0);
        try {
          await subscription?.cancel();
        } finally {
          try {
            await sends?.settle();
            await endpoint?.close();
          } finally {
            _responses.remove(incoming);
            await incoming.close();
          }
        }
      }

      if (sends != null) sends.stalled = true;
      final work = cleanup();
      _retired.add(work);
      final settled = work.then<void>(
        (_) => _retired.remove(work),
        onError: (Object error, StackTrace stack) {
          _retirementError ??= error;
          _retirementStack ??= stack;
          _retired.remove(work);
        },
      );
      // Verified data is independent of a tardy endpoint close. Keep real
      // retirement tracked, but do not hold completion of the file behind it.
      if (hostSettled && sends?.hasPending != true) {
        await settled.timeout(closeTimeout, onTimeout: () {});
      }
    }
  }
}

class VeilCloudCapabilityNetwork implements CloudCapabilityNetworkPort {
  VeilCloudCapabilityNetwork(this._transport);
  final VeilFlutterTransport _transport;

  @override
  Future<CloudCapabilityEndpointPort> host({
    required Uint8List identitySeed,
    required String alias,
    required int endpointId,
    required int providerSlot,
    bool transient = false,
  }) async => _VeilCapabilityEndpointPort(
    await (transient
        ? _transport.hostTransientCapabilityEndpoint(
            identitySeed: identitySeed,
            name: alias,
            endpointId: endpointId,
            providerSlot: providerSlot,
          )
        : _transport.hostCapabilityEndpoint(
            identitySeed: identitySeed,
            name: alias,
            endpointId: endpointId,
            providerSlot: providerSlot,
          )),
  );

  @override
  Future<Uint8List> capabilityAppId({
    required String alias,
    required int endpointId,
  }) => _transport.capabilityAppId(name: alias, endpointId: endpointId);
}

class _VeilCapabilityEndpointPort implements CloudCapabilityEndpointPort {
  _VeilCapabilityEndpointPort(this._endpoint);
  final VeilCapabilityEndpoint _endpoint;

  @override
  Uint8List get servicePublicKey => _endpoint.servicePublicKey;
  @override
  Uint8List get appId => _endpoint.appId;
  @override
  int get endpointId => _endpoint.endpointId;
  @override
  Stream<Uint8List> get messages => _endpoint.messages;
  @override
  Future<void> sendAnonymous({
    required Uint8List servicePublicKey,
    required Uint8List targetAppId,
    required int targetEndpointId,
    required Uint8List data,
  }) => _endpoint.sendAnonymous(
    servicePublicKey: servicePublicKey,
    targetAppId: targetAppId,
    targetEndpointId: targetEndpointId,
    data: data,
  );
  @override
  Future<void> close() => _endpoint.close();
}

class CloudPublicShare {
  const CloudPublicShare({
    required this.shareId,
    required this.itemId,
    required this.contentId,
    required this.link,
    required this.expiresAtMs,
    required this.historyRecorded,
    required this.hostingState,
  });

  final String shareId;
  final String itemId;
  final String contentId;
  final String link;
  final int expiresAtMs;

  /// Whether local restoration/sync history is confirmed on disk. This is
  /// independent of the persisted local link.
  final bool historyRecorded;
  final CloudShareHostingState hostingState;
}

class CloudCapabilityService implements ArchiveCloud {
  CloudCapabilityService(
    this._storage,
    this._network, {
    CloudCapabilitySyncPort? sync,
    DateTime Function()? now,
    Duration Function()? elapsed,
    Future<BootSessionClock?> Function()? bootClock,
    Random? random,
    // Per-chunk wait over the anonymous onion path: must cover our own
    // request-send circuit build (~5 s) plus the host's reply. See the
    // matching 30 s budget on the bearer download loop.
    Duration folderClientTimeout = const Duration(seconds: 30),
    Duration fileClientTimeout = const Duration(seconds: 30),
  }) : _now = now ?? DateTime.now,
       _elapsed = elapsed ?? startContinuousElapsedClock(),
       _bootClockReader = bootClock,
       _random = random ?? Random.secure(),
       // ignore: prefer_initializing_formals
       _folderClientTimeout = folderClientTimeout,
       // ignore: prefer_initializing_formals
       _fileClientTimeout = fileClientTimeout,
       // ignore: prefer_initializing_formals
       _sync = sync;

  final Duration _folderClientTimeout;
  final Duration _fileClientTimeout;

  static const _registrySetting = 'cloud.capabilities.v1';
  static const _eventsSetting = 'cloud.capability.events.v1';
  static const _registryFile = 'cloud.capabilities.registry.v2';
  static const _eventsFile = 'cloud.capability.events.v2';
  static const _folderRegistryFile = 'cloud.folder.capabilities.registry.v1';
  static const _folderRegistrySetting = 'cloud.folder.capabilities.v1';
  static const _manifestPrefix = kContentManifestFilePrefix;
  static const _providerEndpointBase = 40;
  static const _returnEndpointId = 48;
  static const maxActiveShares = 6;
  static const maxShareHistory = 256;
  static const defaultLifetime = Duration(days: 7);

  final Storage _storage;
  final CloudCapabilityNetworkPort _network;
  final DateTime Function() _now;
  final Duration Function() _elapsed;
  final Future<BootSessionClock?> Function()? _bootClockReader;
  BootSessionClock? _bootClock;
  static const _bootDeadlineFile = 'local.cloud.host-deadlines.v1';
  static const _maxBootDeadlines = 512;
  final _bootDeadlines = <String, BootRelativeDeadline>{};
  bool _bootDeadlineDirty = false;
  int _bootDeadlineRevision = 0;
  bool _bootDeadlineWritable = false;

  void _forgetBootDeadline(String key) {
    if (_bootDeadlines.remove(key) != null) {
      _bootDeadlineDirty = true;
      _bootDeadlineRevision++;
    }
  }

  Future<void> _loadBootDeadlines() async {
    final read = _bootClockReader;
    if (read == null) return;
    _bootDeadlineWritable = false;
    _bootDeadlineDirty = false;
    _bootDeadlines.clear();
    try {
      _bootClock = await read();
      if (_bootClock == null || _closed) return;
      final bytes = await _metadataTasks
          .runRequired(
            () => _storage.loadFile(_bootDeadlineFile, maxBytes: 128 * 1024),
          )
          .timeout(const Duration(seconds: 5));
      if (_closed) return;
      if (bytes == null) {
        if (await _storage.hasFile(_bootDeadlineFile)) {
          throw StateError('unreadable local share duration metadata');
        }
      } else {
        final data = jsonDecode(utf8.decode(bytes));
        if (data is! Map || data.length > _maxBootDeadlines) {
          throw const FormatException('local share duration metadata');
        }
        final read = <String, BootRelativeDeadline>{};
        for (final entry in data.entries) {
          final value = BootRelativeDeadline.parse(entry.value);
          if (entry.key is! String ||
              _shareKey(_decode32(entry.key as String)) != entry.key ||
              value == null) {
            throw const FormatException('local share duration row');
          }
          if (value.marker == _bootClock!.marker) {
            read[entry.key as String] = value;
          }
        }
        _bootDeadlines
          ..clear()
          ..addAll(read);
      }
      _bootDeadlineWritable = true;
    } catch (error, stack) {
      // Optional local evidence cannot replace authenticated calendar expiry.
      // Do not overwrite a witness file whose contents were not established.
      _recordCloudFailure('cloud-local-duration-read', error, stack);
    }
  }

  Duration? _bootRemaining(String key, int expiry) =>
      _bootDeadlines[key]?.remaining(_bootClock, expiry);

  bool _retainCalendarRefused(String key, int expiry) =>
      (_bootRemaining(key, expiry) ?? Duration.zero) > Duration.zero;

  Future<void> _saveBootDeadlines() async {
    if (!_bootDeadlineWritable || !_bootDeadlineDirty || _closed) return;
    try {
      final revision = _bootDeadlineRevision;
      await _saveConfirmedMetadata(
        _bootDeadlineFile,
        jsonEncode({
          for (final entry in _bootDeadlines.entries)
            entry.key: entry.value.toJson(),
        }),
      );
      _bootDeadlineDirty = _bootDeadlineRevision != revision;
    } catch (error, stack) {
      _recordCloudFailure('cloud-local-duration-write', error, stack);
    }
  }

  Future<void> _rememberBootDeadline(
    String key,
    BootRelativeDeadline? witness,
  ) async {
    if (witness == null ||
        !_bootDeadlineWritable ||
        _bootDeadlines.containsKey(key) ||
        _bootDeadlines.length >= _maxBootDeadlines) {
      return;
    }
    _bootDeadlines[key] = witness;
    _bootDeadlineDirty = true;
    _bootDeadlineRevision++;
    await _saveBootDeadlines();
  }

  // A host endpoint can be replaced while the service lives. Share lifetimes
  // must survive that replacement and must not be reset by a listing refresh.
  final _hostLifetimes = <String, LocalExpiryBound>{};

  LocalExpiryBound _hostLifetime(
    String key,
    int expiresAtMs, {
    Duration? observedDeadline,
  }) {
    final prior = _hostLifetimes[key];
    if (prior != null && prior.expiresAtMs <= expiresAtMs) return prior;
    final bootRemaining = _bootRemaining(key, expiresAtMs);
    if (bootRemaining != null) {
      final bootDeadline = _elapsed() + bootRemaining;
      final wallRefused = _now().millisecondsSinceEpoch >= expiresAtMs;
      final calendarDeadline =
          observedDeadline ??
          LocalExpiryBound.projectedDeadline(
            expiresAtMs,
            _now().millisecondsSinceEpoch,
            _elapsed(),
          );
      observedDeadline = wallRefused || bootDeadline < calendarDeadline
          ? bootDeadline
          : calendarDeadline;
    }
    final next = LocalExpiryBound(
      expiresAtMs: expiresAtMs,
      wall: _now,
      elapsed: _elapsed,
      deadline: observedDeadline,
    );
    final bound = prior != null && prior.deadline < next.deadline
        ? LocalExpiryBound(
            expiresAtMs: expiresAtMs,
            wall: _now,
            elapsed: _elapsed,
            deadline: prior.deadline,
          )
        : next;
    return _hostLifetimes[key] = bound;
  }

  bool _hostLifetimeValid(String key, int expiresAtMs) {
    // A cold expired calendar reading remains a refusal, not proof that we
    // have observed the real elapsed lifetime. Keep the existing possibility
    // of re-evaluating an unhosted history row after a clock correction.
    if (_now().millisecondsSinceEpoch >= expiresAtMs) return false;
    return _hostLifetime(key, expiresAtMs).valid;
  }

  final Random _random;
  final CloudCapabilitySyncPort? _sync;
  final Map<String, _HostedShare> _shares = {};
  final Map<String, _RegistryRow> _rows = {};
  final Map<String, CloudCapability> _capabilities = {};
  // Folder bearer shares are LOCAL-hosted only in v1: a folder link is an
  // anonymous bearer capability, so the holder need not be in the owner's
  // device group and no cross-device rehost is required for the core feature.
  // Rows persist locally so hosting survives restart; sharing the same
  // provider-endpoint pool and slot budget as file shares.
  final Map<String, _HostedFolderShare> _folderShares = {};
  final Map<String, _FolderRegistryRow> _folderRows = {};
  final Map<String, CloudFolderCapability> _folderCaps = {};
  // Keep validated folder rows in the shared slot/history budget before
  // startup reconciliation has settled their withdrawals.
  final Set<String> _restoringFolderKeys = {};
  final Map<String, DeviceSyncEvent> _events = {};
  // An exception may occur after the storage commit. Do not overwrite an
  // uncertain history snapshot until a subsequent read settles its outcome.
  Map<String, DeviceSyncEvent>? _pendingEventWrite;
  ({
    String? before,
    String after,
    _RegistryRow row,
    CloudCapability capability,
  })?
  _pendingFileCreate;
  ({
    String? before,
    String after,
    _FolderRegistryRow row,
    CloudFolderCapability capability,
  })?
  _pendingFolderCreate;
  final Map<int, CloudCapabilityEndpointPort> _provisionalEndpoints = {};
  // Recovery may run in background before the original caller retries.
  // Match that retry once to the already committed creation.
  final Set<String> _recoveredFileCreations = {};
  final Set<String> _recoveredFolderCreations = {};
  bool _fileRegistryDirty = false;
  bool _folderRegistryDirty = false;
  bool _shareScrubPending = false;
  final Map<int, Future<void>> _retiringEndpoints = {};
  final Set<int> _failedRetiringEndpoints = {};
  final Set<int> _creatingEndpoints = {};
  final Set<int> _lateCreatingEndpoints = {};
  StreamSubscription<void>? _syncSubscription;
  Timer? _syncTimer;
  Timer? _hostingRetryTimer;
  bool _hostingRetryActive = false;
  bool _hostingClockDeferredTimer = false;
  Duration _hostingRetryDelay = _restoreWait;
  Future<void>? _started, _closing, _closeWait;
  final _metadataTasks = AsyncTasks();
  Future<void> _mutation = Future.value();
  bool _closed = false;

  // Track the whole read, including the final storage commit. Closing the
  // response streams wakes pending matchers before joining these operations.
  final _publicLinkTasks = AsyncTasks();
  final _receivingContent = <String, Future<CloudCapability>>{};
  final _contentReads = AsyncReadScope();
  final _listingFlights = <String, Future<CloudFolderListing>>{};
  final _eventPosts = <String>{};
  final _restoreHosts = <int, Future<void>>{};
  static const _restoreWait = Duration(seconds: 2);
  Future<void>? _syncReconcile;
  bool _syncReconcilePending = false;

  static const contentProbeTimeout = Duration(seconds: 20);
  static const serviceCloseTimeout =
      CloudCapabilityReturnEndpoints.retirementTimeout;
  final _returnEndpoints = CloudCapabilityReturnEndpoints();
  int _lastTimestamp = 0;

  Future<void> start() {
    if (_closed) {
      return Future.error(StateError('cloud capability service is closed'));
    }
    return _started ??= _start();
  }

  Future<void> _start() async {
    final timing = devLogEnabled ? (Stopwatch()..start()) : null;
    final generation = devLogEnabled ? identityHashCode(this) : 0;
    devLog(
      () =>
          'xVeil[capability-start]: begin generation=$generation sync=${_sync != null}',
    );
    // The event log is read FIRST, because it is the authority on what was
    // revoked; the registry is only what was last written. Hosting from the
    // registry and consulting the log afterwards meant a revoked share was
    // served again from the moment the app opened until the first reconcile —
    // and if its row had survived a crash, served for its whole lifetime.
    final List<DeviceSyncEvent> events;
    final List<(_RegistryRow, CloudCapability)> files;
    final List<(_FolderRegistryRow, CloudFolderCapability, CloudFolderListing)>?
    folders;
    try {
      await _loadBootDeadlines();
      if (_closed) return;
      events = await _readEvents();
      devLog(
        () =>
            'xVeil[capability-start]: events loaded generation=$generation ${timing!.elapsedMilliseconds}ms',
      );
      if (_closed) return;
      // Validate both registries before hosting or writing either one. A
      // failed read must not become an empty (or partially decoded) snapshot.
      files = await _readFileRows();
      if (_closed) return;
      folders = await _readFolderRows();
    } catch (_) {
      // Nothing has been published or mutated yet, so an explicit retry is
      // safe. Do not reset this future for failures later during hosting.
      _hostLifetimes.clear();
      if (!_closed) _started = null;
      rethrow;
    }
    devLog(
      () =>
          'xVeil[capability-start]: registries loaded generation=$generation ${timing!.elapsedMilliseconds}ms',
    );
    if (_closed) return;
    for (final event in events) {
      _events[event.key] = event;
      if (event.tsMs > _lastTimestamp) _lastTimestamp = event.tsMs;
    }
    if (folders != null) {
      for (final (_, capability, _) in folders) {
        final key = _shareKey(capability.shareId);
        if (_events[key]?.payload['deleted'] != true) {
          _restoringFolderKeys.add(key);
        }
      }
    }
    for (final (row, capability) in files) {
      final key = _shareKey(capability.shareId);
      if (_events[key]?.payload['deleted'] == true) {
        _shareScrubPending = true;
        continue;
      }
      _rows[key] = row;
      _capabilities[key] = capability;
    }
    // The history is authoritative. Recover an event whose registry cache
    // write did not land, including offline startup with no sync port.
    await _mergeCommittedRows();
    if (_closed) return;
    for (final entry in _rows.entries) {
      if (_closed) return;
      final capability = _capabilities[entry.key]!;
      if (!_hostLifetimeValid(entry.key, capability.expiresAtMs)) continue;
      try {
        await _host(entry.value, capability);
      } catch (_) {
        // Retain the recorded row even if the network is not ready.
      }
    }
    if (_closed) return;
    _fileRegistryDirty = true;
    await _repairRegistryCaches();
    devLog(
      () =>
          'xVeil[capability-start]: registry saved generation=$generation ${timing!.elapsedMilliseconds}ms',
    );
    if (_closed) return;
    await _recordMissingFileEvents();
    if (_closed) return;
    await _reconcileSync();
    devLog(
      () =>
          'xVeil[capability-start]: inventory settled generation=$generation ${timing!.elapsedMilliseconds}ms',
    );
    if (_closed) return;
    await _restoreFolderRows(folders);
    _restoringFolderKeys.clear();
    if (_closed) return;
    final sync = _sync;
    if (sync != null) {
      _syncSubscription = sync.changes.listen(
        (_) {
          _syncTimer?.cancel();
          _syncTimer = Timer(
            const Duration(milliseconds: 250),
            () => unawaited(_reconcileSync(background: true)),
          );
        },
        onError: (Object error, StackTrace stack) {
          _recordCloudFailure('cloud-capability-sync-stream', error, stack);
          _scheduleRestoreReconcile();
        },
      );
      // Cover updates that arrived during restoration, before the listener
      // was installed. No parallel mutation may run during initial restore.
      _scheduleRestoreReconcile();
    }
    _scheduleHostRecovery();
    devLog(
      () =>
          'xVeil[capability-start]: ready generation=$generation ${timing!.elapsedMilliseconds}ms',
    );
  }

  Future<List<(_RegistryRow, CloudCapability)>> _readFileRows() async {
    final raw = await _loadMetadata(_registryFile, _registrySetting);
    final wall = _now().millisecondsSinceEpoch;
    final elapsed = _elapsed();
    final rows = await _decodeFileRows(
      raw,
      nowMs: wall,
      closed: () => _closed,
      retainCalendarRefused: (cap) =>
          _retainCalendarRefused(_shareKey(cap.shareId), cap.expiresAtMs),
    );
    for (final (_, capability) in rows) {
      _hostLifetime(
        _shareKey(capability.shareId),
        capability.expiresAtMs,
        observedDeadline: LocalExpiryBound.projectedDeadline(
          capability.expiresAtMs,
          wall,
          elapsed,
        ),
      );
    }
    return rows;
  }

  static Future<List<(_RegistryRow, CloudCapability)>> _decodeFileRows(
    String? raw, {
    required int nowMs,
    bool Function()? closed,
    bool Function(CloudCapability)? retainCalendarRefused,
  }) async {
    final values = _metadataList(raw);
    if (values.length > maxActiveShares) {
      throw const FormatException('cloud file share registry limit');
    }
    final rows = <(_RegistryRow, CloudCapability)>[];
    final seen = <String>{};
    for (final value in values) {
      if (closed?.call() == true) break;
      final row = _RegistryRow.parse(value);
      if (row == null) {
        throw const FormatException('cloud file share registry row');
      }
      final CloudCapability capability;
      try {
        capability = await CloudCapabilityCodec.parse(row.link);
      } catch (_) {
        throw const FormatException('cloud file share registry link');
      }
      if (!seen.add(_shareKey(capability.shareId)) ||
          row.contentId != capability.manifest.contentId) {
        throw const FormatException('cloud file share registry mismatch');
      }
      if (capability.expiresAtMs <= nowMs &&
          retainCalendarRefused?.call(capability) != true) {
        continue;
      }
      if (!_validProviderEndpoint(capability.endpointId)) {
        throw const FormatException('cloud file share registry endpoint');
      }
      rows.add((row, capability));
    }
    return rows;
  }

  Future<List<(_FolderRegistryRow, CloudFolderCapability, CloudFolderListing)>?>
  _readFolderRows() async {
    final raw = await _loadMetadata(
      _folderRegistryFile,
      _folderRegistrySetting,
    );
    if (raw == null) return null;
    final values = _metadataList(raw);
    if (values.length > maxActiveShares) {
      throw const FormatException('cloud folder share registry limit');
    }
    final rows =
        <(_FolderRegistryRow, CloudFolderCapability, CloudFolderListing)>[];
    final seen = <String>{};
    for (final value in values) {
      if (_closed) break;
      final row = _FolderRegistryRow.parse(value);
      if (row == null) {
        throw const FormatException('cloud folder share registry row');
      }
      final listing = CloudFolderListing.fromJson(row.listingJson);
      final ParsedCloudLink parsed;
      try {
        parsed = await CloudCapabilityCodec.parseLink(row.link);
      } catch (_) {
        throw const FormatException('cloud folder share registry link');
      }
      if (parsed is! ParsedCloudFolderLink ||
          listing == null ||
          listing.revision != row.listingRevision ||
          listing.name != row.folderName) {
        throw const FormatException('cloud folder share registry mismatch');
      }
      final capability = parsed.capability;
      if (!seen.add(_shareKey(capability.shareId))) {
        throw const FormatException('cloud folder share registry duplicate');
      }
      final wall = _now().millisecondsSinceEpoch;
      if (capability.expiresAtMs <= wall &&
          !_retainCalendarRefused(
            _shareKey(capability.shareId),
            capability.expiresAtMs,
          )) {
        continue;
      }
      if (!_validProviderEndpoint(capability.endpointId)) {
        throw const FormatException('cloud folder share registry endpoint');
      }
      _hostLifetime(
        _shareKey(capability.shareId),
        capability.expiresAtMs,
        observedDeadline: LocalExpiryBound.projectedDeadline(
          capability.expiresAtMs,
          wall,
          _elapsed(),
        ),
      );
      rows.add((row, capability, listing));
    }
    return rows;
  }

  /// Re-host validated persisted folder shares after the event log settles.
  /// A row whose network host fails stays available for the next unlock.
  Future<void> _restoreFolderRows(
    List<(_FolderRegistryRow, CloudFolderCapability, CloudFolderListing)>? rows,
  ) async {
    if (rows == null) return;
    for (final (row, capability, listing) in rows) {
      if (_closed) return;
      final key = _shareKey(capability.shareId);
      if (_events[key]?.payload['deleted'] == true) continue;
      _folderRows[key] = row;
      _folderCaps[key] = capability;
      if (!_hostLifetimeValid(key, capability.expiresAtMs)) continue;
      try {
        await _hostFolder(row, capability, listing);
      } catch (_) {}
    }
    if (!_closed) {
      _folderRegistryDirty = true;
      await _repairRegistryCaches();
    }
  }

  Future<void> _restoreHost(int endpointId, Future<void> Function() action) {
    final active = _restoreHosts[endpointId];
    if (active != null) return active.timeout(_restoreWait);
    if (_closed ||
        _creatingEndpoints.contains(endpointId) ||
        _lateCreatingEndpoints.contains(endpointId) ||
        _retiringEndpoints.containsKey(endpointId) ||
        _failedRetiringEndpoints.contains(endpointId)) {
      return Future.error(StateError('share endpoint still retiring'));
    }
    _creatingEndpoints.add(endpointId);
    late final Future<void> work;
    work = Future<void>.sync(action).whenComplete(() {
      _creatingEndpoints.remove(endpointId);
      if (identical(_restoreHosts[endpointId], work)) {
        _restoreHosts.remove(endpointId);
      }
    });
    _restoreHosts[endpointId] = work;
    return work.timeout(_restoreWait);
  }

  Future<void> _hostFolder(
    _FolderRegistryRow row,
    CloudFolderCapability capability,
    CloudFolderListing listing,
  ) => _restoreHost(
    capability.endpointId,
    () => _hostFolderNow(row, capability, listing),
  );

  Future<void> _hostFolderNow(
    _FolderRegistryRow row,
    CloudFolderCapability capability,
    CloudFolderListing listing,
  ) async {
    final seed = _decode32(row.seed);
    CloudCapabilityEndpointPort? endpoint;
    try {
      final providerSlot = await _providerSlot();
      endpoint = await _hostNew(
        identitySeed: seed,
        alias: row.alias,
        endpointId: capability.endpointId,
        providerSlot: providerSlot,
      );
      if (!_equal(endpoint.servicePublicKey, capability.servicePublicKey) ||
          !_equal(endpoint.appId, capability.appId) ||
          endpoint.endpointId != capability.endpointId) {
        throw StateError('folder capability endpoint mismatch');
      }
      final key = _shareKey(capability.shareId);
      if (_closed ||
          !identical(_folderRows[key], row) ||
          _events[key]?.payload['deleted'] == true) {
        throw StateError('folder share changed during restore');
      }
      final host = CloudFolderShareHost(
        capability: capability,
        storage: _FolderShareStorageAdapter(_storage),
        listing: listing,
        send: endpoint.sendAnonymous,
        now: _now,
        lifetime: _hostLifetime(key, capability.expiresAtMs),
      );
      final hosted = _HostedFolderShare(
        row,
        capability,
        endpoint,
        host,
        providerSlot,
      );
      _listenFolder(hosted);
      await _installFolder(_shareKey(capability.shareId), hosted);
      // A STORED listing that will not seal must not cost the share its host.
      // It used to: the throw closed the endpoint and the row stayed in the
      // registry with nothing hosting it, so `refreshFolderShare` answered
      // "unknown share" and every restart repeated the same failure — the
      // share could not serve and could not be replaced either (audit XV-18).
      // Host it silent instead: it publishes nothing until a listing that CAN
      // be sealed replaces it, and replacing it is now possible.
      try {
        await host.ready;
      } catch (error) {
        devLog(
          () =>
              'xVeil[cloud]: stored folder listing rev '
              '${row.listingRevision} could not be sealed ($error) — hosting '
              'the share silent so it can be republished',
        );
      }
    } catch (_) {
      await endpoint?.close();
      rethrow;
    } finally {
      seed.fillRange(0, seed.length, 0);
    }
  }

  Future<List<CloudPublicShare>> listShares() async {
    await start();
    return _serialized(() async {
      _requireOpen();
      await _recoverPendingRegistryCreations();
      // If the registry write landed but the history write did not, retry
      // recording the existing share, not creating another link. A listing
      // must not observe another operation's provisional in-memory rows.
      await _recordMissingFileEvents();
      await _repairRegistryCaches();
      _requireOpen();
      _scheduleHostRecovery();
      return [
        for (final entry in _capabilities.entries)
          _publicFileShare(entry.key, _rows[entry.key]!, entry.value),
      ];
    });
  }

  CloudPublicShare _publicFileShare(
    String key,
    _RegistryRow row,
    CloudCapability capability,
  ) => CloudPublicShare(
    shareId: key,
    itemId: row.itemId,
    contentId: row.contentId,
    link: row.link,
    expiresAtMs: capability.expiresAtMs,
    historyRecorded: _fileEventMatches(_events[key], row),
    hostingState: _fileHostingState(key, capability),
  );

  CloudShareHostingState _fileHostingState(
    String key,
    CloudCapability capability,
  ) {
    if (!_hostLifetimeValid(key, capability.expiresAtMs)) {
      return CloudShareHostingState.expired;
    }
    final hosted = _shares[key];
    return hosted != null && _canServe(hosted)
        ? CloudShareHostingState.ready
        : CloudShareHostingState.pending;
  }

  CloudShareHostingState _folderHostingState(
    String key,
    CloudFolderCapability capability,
  ) {
    if (!_hostLifetimeValid(key, capability.expiresAtMs)) {
      return CloudShareHostingState.expired;
    }
    final hosted = _folderShares[key];
    if (_closed || hosted == null || !hosted.streamReady) {
      return CloudShareHostingState.pending;
    }
    if (hosted.host.hasPublishedListing &&
        hosted.host.revision == _folderRows[key]?.listingRevision) {
      return CloudShareHostingState.ready;
    }
    return hosted.host.needsListingRefresh
        ? CloudShareHostingState.needsRefresh
        : CloudShareHostingState.pending;
  }

  static bool _fileEventMatches(DeviceSyncEvent? event, _RegistryRow row) {
    if (event?.payload['deleted'] != false) return false;
    final saved = _RegistryRow.parse(event!.payload['row']);
    return saved != null && _sameRegistryRow(saved, row);
  }

  static bool _sameRegistryRow(_RegistryRow left, _RegistryRow right) =>
      left.link == right.link &&
      left.itemId == right.itemId &&
      left.contentId == right.contentId &&
      left.seed == right.seed &&
      left.alias == right.alias;

  Future<void> _recordMissingFileEvents() async {
    await _recoverPendingEventWrite();
    for (final entry in _rows.entries.toList()) {
      if (_closed) return;
      if (!_events.containsKey(entry.key)) {
        if (!await _recordCapabilityEvent(
          entry.key,
          deleted: false,
          row: entry.value,
        )) {
          _scheduleRestoreReconcile();
          break;
        }
      }
    }
  }

  Future<CloudPublicShare> createShare(
    CloudItem item, {
    Duration lifetime = defaultLifetime,
  }) async {
    await start();
    if (_closed ||
        item.deleted ||
        item.contentId == null ||
        lifetime <= Duration.zero) {
      throw StateError('cloud item cannot be shared');
    }
    final recovered = await _serialized(() async {
      await _recoverPendingRegistryCreations();
      _requireOpen();
      for (final key in _recoveredFileCreations.toList()) {
        final row = _rows[key];
        final capability = _capabilities[key];
        if (row == null ||
            capability == null ||
            !_hostLifetimeValid(key, capability.expiresAtMs)) {
          _recoveredFileCreations.remove(key);
          continue;
        }
        if (row.itemId != item.id ||
            row.contentId != item.contentId ||
            capability.revision != item.revision ||
            capability.mime != item.mime) {
          continue;
        }
        await _recordMissingFileEvents();
        if (_rows[key]?.link != row.link) continue;
        if (!_shares.containsKey(key)) {
          try {
            await _host(row, capability);
          } catch (_) {}
        }
        _requireOpen();
        _scheduleHostRecovery();
        _recoveredFileCreations.remove(key);
        return _publicFileShare(key, row, capability);
      }
      return null;
    });
    if (recovered != null) return recovered;
    if (_rows.length + _folderRows.length + _creatingEndpoints.length >=
        maxActiveShares) {
      throw StateError('public share limit reached');
    }
    if (_events.length >= maxShareHistory) {
      throw StateError('public share history limit reached');
    }
    if (!await _storage.hasFile(item.contentId!)) {
      throw StateError('cloud item is not stored locally');
    }
    final manifestRaw = await _storage.loadFile(
      '$_manifestPrefix${item.contentId}',
    );
    if (manifestRaw == null) throw StateError('cloud manifest is missing');
    final manifest = _decodeManifest(manifestRaw);
    if (manifest == null || manifest.contentId != item.contentId) {
      throw StateError('cloud manifest is invalid');
    }

    final endpointId = _allocateProviderEndpoint();
    final seed = _randomBytes(32);
    final storedSeed = Uint8List.fromList(seed);
    final alias = _base64(_randomBytes(32));
    _creatingEndpoints.add(endpointId);
    CloudCapabilityEndpointPort? endpoint;
    String? mintedKey;
    try {
      final providerSlot = await _providerSlot().timeout(
        const Duration(seconds: 30),
      );
      if (_closed) throw StateError('cloud capability service is closed');
      endpoint = await _hostNew(
        identitySeed: seed,
        alias: alias,
        endpointId: endpointId,
        providerSlot: providerSlot,
      );
      _provisionalEndpoints[endpointId] = endpoint;
      _requireOpen();
      final elapsedDeadline = _elapsed() + lifetime;
      final expiresAtMs = _now().add(lifetime).millisecondsSinceEpoch;
      final bootWitness = BootRelativeDeadline.observe(
        _bootClock,
        expiresAtMs,
        lifetime,
      );
      final link = await CloudCapabilityCodec.create(
        manifest: manifest,
        revision: item.revision,
        expiresAtMs: expiresAtMs,
        servicePublicKey: endpoint.servicePublicKey,
        appId: endpoint.appId,
        endpointId: endpoint.endpointId,
        mime: item.mime,
        random: _random,
      );
      final capability = await CloudCapabilityCodec.parse(link);
      final shareKey = mintedKey = _shareKey(capability.shareId);
      final bound = _hostLifetime(
        shareKey,
        expiresAtMs,
        observedDeadline: elapsedDeadline,
      );
      final row = _RegistryRow(
        itemId: item.id,
        contentId: item.contentId!,
        seed: _base64(storedSeed),
        alias: alias,
        link: link,
      );
      final hosted = _HostedShare(
        row,
        capability,
        endpoint,
        providerSlot,
        bound,
      );
      return await _serialized(() async {
        await _recoverPendingRegistryCreations();
        if (_closed || _rows.length + _folderRows.length >= maxActiveShares) {
          throw StateError('cloud capability service is closed or full');
        }
        if (_events.length >= maxShareHistory) {
          throw StateError('public share history limit reached');
        }
        await _rememberBootDeadline(shareKey, bootWitness);
        await _stageFileCreation(row, capability);
        // Only now may the new row become visible or start serving.
        _rows[shareKey] = row;
        _capabilities[shareKey] = capability;
        if (!_closed) {
          _listen(hosted);
          await _install(shareKey, hosted);
          _provisionalEndpoints.remove(endpointId);
          if (!await _recordCapabilityEvent(
            shareKey,
            deleted: false,
            row: row,
          )) {
            _scheduleRestoreReconcile();
          }
        } else {
          _retireProvisionalEndpoint(endpointId);
        }
        _scheduleHostRecovery();
        return _publicFileShare(shareKey, row, capability);
      });
    } catch (_) {
      _retireProvisionalEndpoint(endpointId);
      rethrow;
    } finally {
      seed.fillRange(0, seed.length, 0);
      storedSeed.fillRange(0, storedSeed.length, 0);
      _creatingEndpoints.remove(endpointId);
      final key = mintedKey;
      if (key != null &&
          !_rows.containsKey(key) &&
          (_pendingFileCreate == null ||
              _shareKey(_pendingFileCreate!.capability.shareId) != key)) {
        _hostLifetimes.remove(key);
        _forgetBootDeadline(key);
      }
    }
  }

  /// True means confirmed local withdrawal, not confirmation of every
  /// subsequent cleanup or delivery to another device.
  Future<bool> revoke(String shareId) async =>
      (await revokeWithStatus(shareId)).revoked;

  Future<CloudShareRevocationResult> revokeWithStatus(String shareId) =>
      _revokeLocally(shareId, folder: false);

  List<CloudFolderShareInfo> listFolderShares() => [
    for (final entry in _folderCaps.entries)
      _publicFolderShare(entry.key, _folderRows[entry.key]!, entry.value),
  ];

  CloudFolderShareInfo _publicFolderShare(
    String key,
    _FolderRegistryRow row,
    CloudFolderCapability capability,
  ) => CloudFolderShareInfo(
    shareId: key,
    folderId: row.folderId,
    folderName: row.folderName,
    link: row.link,
    listingRevision: row.listingRevision,
    expiresAtMs: capability.expiresAtMs,
    hostingState: _folderHostingState(key, capability),
  );

  /// Read the duration of this exact locally owned folder link. A calendar
  /// refusal alone must not cause the public-directory owner to irrevocably
  /// withdraw a share whose locally observed lifetime has not ended.
  Future<HostedFolderLifetime> directoryFolderLifetime(
    String shareId,
    String link,
  ) async {
    await start();
    return _serialized(() async {
      _requireOpen();
      if (_events[shareId]?.payload['deleted'] == true) {
        return HostedFolderLifetime.ended;
      }
      final row = _folderRows[shareId];
      final cap = _folderCaps[shareId];
      if (row == null || row.link != link || cap == null) {
        return HostedFolderLifetime.unknown;
      }
      final bound = _hostLifetimes[shareId];
      if (bound == null) return HostedFolderLifetime.unknown;
      if (_elapsed() >= bound.deadline) return HostedFolderLifetime.ended;
      if (_now().millisecondsSinceEpoch >= cap.expiresAtMs) {
        return HostedFolderLifetime.calendarRefused;
      }
      return HostedFolderLifetime.live;
    });
  }

  /// User actions require a settled snapshot, not a provisional row or
  /// an unresolved storage acknowledgement.
  Future<List<CloudFolderShareInfo>> listFolderSharesSettled() async {
    await start();
    return _serialized(() async {
      _requireOpen();
      await _recoverPendingRegistryCreations();
      await _recoverPendingEventWrite();
      await _repairRegistryCaches();
      _requireOpen();
      _scheduleHostRecovery();
      return listFolderShares();
    });
  }

  /// Host a bearer share for one folder. [entries] is the folder's listing
  /// tree built by the caller (recursive, locally-present files only). One
  /// endpoint and one slot are consumed; the link pins listing revision 1 as
  /// the holder's rollback floor.
  Future<CloudFolderShareInfo> createFolderShare({
    required String folderId,
    required String folderName,
    required List<CloudFolderListingEntry> entries,
    Duration lifetime = defaultLifetime,
  }) async {
    await start();
    if (_closed || lifetime <= Duration.zero) {
      throw StateError('folder cannot be shared');
    }
    final listing = CloudFolderListing(
      name: folderName,
      revision: 1,
      entries: entries,
    );
    if (CloudFolderListing.fromJson(listing.toJson()) == null) {
      throw StateError('folder listing is invalid or too large');
    }
    final recovered = await _serialized(() async {
      await _recoverPendingRegistryCreations();
      _requireOpen();
      for (final key in _recoveredFolderCreations.toList()) {
        final row = _folderRows[key];
        final capability = _folderCaps[key];
        if (row == null ||
            capability == null ||
            !_hostLifetimeValid(key, capability.expiresAtMs)) {
          _recoveredFolderCreations.remove(key);
          continue;
        }
        if (row.folderId != folderId ||
            jsonEncode(row.listingJson) != jsonEncode(listing.toJson())) {
          continue;
        }
        if (!_folderShares.containsKey(key)) {
          try {
            await _hostFolder(row, capability, listing);
          } catch (_) {}
        }
        _requireOpen();
        _scheduleHostRecovery();
        _recoveredFolderCreations.remove(key);
        return listFolderShares().firstWhere((share) => share.shareId == key);
      }
      return null;
    });
    if (recovered != null) return recovered;
    if (_rows.length + _folderRows.length + _creatingEndpoints.length >=
        maxActiveShares) {
      throw StateError('public share limit reached');
    }
    final endpointId = _allocateProviderEndpoint();
    final seed = _randomBytes(32);
    final storedSeed = Uint8List.fromList(seed);
    final alias = _base64(_randomBytes(32));
    _creatingEndpoints.add(endpointId);
    CloudCapabilityEndpointPort? endpoint;
    String? mintedKey;
    try {
      final providerSlot = await _providerSlot().timeout(
        const Duration(seconds: 30),
      );
      if (_closed) throw StateError('cloud capability service is closed');
      endpoint = await _hostNew(
        identitySeed: seed,
        alias: alias,
        endpointId: endpointId,
        providerSlot: providerSlot,
      );
      _provisionalEndpoints[endpointId] = endpoint;
      _requireOpen();
      final elapsedDeadline = _elapsed() + lifetime;
      final expiresAtMs = _now().add(lifetime).millisecondsSinceEpoch;
      final bootWitness = BootRelativeDeadline.observe(
        _bootClock,
        expiresAtMs,
        lifetime,
      );
      final link = await CloudCapabilityCodec.createFolder(
        folderName: folderName,
        listingRevision: 1,
        expiresAtMs: expiresAtMs,
        servicePublicKey: endpoint.servicePublicKey,
        appId: endpoint.appId,
        endpointId: endpoint.endpointId,
        random: _random,
      );
      final capability =
          (await CloudCapabilityCodec.parseLink(link)) as ParsedCloudFolderLink;
      final shareKey = mintedKey = _shareKey(capability.capability.shareId);
      final bound = _hostLifetime(
        shareKey,
        expiresAtMs,
        observedDeadline: elapsedDeadline,
      );
      final row = _FolderRegistryRow(
        folderId: folderId,
        folderName: folderName,
        seed: _base64(storedSeed),
        alias: alias,
        link: link,
        listingRevision: 1,
        listingJson: listing.toJson(),
      );
      final host = CloudFolderShareHost(
        capability: capability.capability,
        storage: _FolderShareStorageAdapter(_storage),
        listing: listing,
        send: endpoint.sendAnonymous,
        now: _now,
        lifetime: bound,
      );
      await host.ready;
      final hosted = _HostedFolderShare(
        row,
        capability.capability,
        endpoint,
        host,
        providerSlot,
      );
      return await _serialized(() async {
        await _recoverPendingRegistryCreations();
        if (_closed || _rows.length + _folderRows.length >= maxActiveShares) {
          throw StateError('cloud capability service is closed or full');
        }
        await _rememberBootDeadline(shareKey, bootWitness);
        await _stageFolderCreation(row, capability.capability);
        _folderRows[shareKey] = row;
        _folderCaps[shareKey] = capability.capability;
        if (!_closed) {
          _listenFolder(hosted);
          await _installFolder(shareKey, hosted);
          _provisionalEndpoints.remove(endpointId);
        } else {
          _retireProvisionalEndpoint(endpointId);
        }
        _scheduleHostRecovery();
        return _publicFolderShare(shareKey, row, capability.capability);
      });
    } catch (_) {
      _retireProvisionalEndpoint(endpointId);
      rethrow;
    } finally {
      seed.fillRange(0, seed.length, 0);
      storedSeed.fillRange(0, storedSeed.length, 0);
      _creatingEndpoints.remove(endpointId);
      final key = mintedKey;
      if (key != null &&
          !_folderRows.containsKey(key) &&
          (_pendingFolderCreate == null ||
              _shareKey(_pendingFolderCreate!.capability.shareId) != key)) {
        _hostLifetimes.remove(key);
        _forgetBootDeadline(key);
      }
    }
  }

  /// Republish a folder share with a fresh listing tree (revision bumped). A
  /// file removed from [entries] stops being served the instant the host
  /// swaps its listing. Returns false if the share is unknown.
  Future<bool> refreshFolderShare(
    String shareId, {
    required String folderName,
    required List<CloudFolderListingEntry> entries,
  }) async {
    await start();
    return _serialized(() async {
      await _recoverPendingRegistryCreations();
      await _recoverPendingEventWrite();
      final hosted = _folderShares[shareId];
      final row = _folderRows[shareId];
      if (hosted == null || row == null) return false;
      final nextRevision =
          max(row.listingRevision, hosted.attemptedRevision) + 1;
      final listing = CloudFolderListing(
        name: folderName,
        revision: nextRevision,
        entries: entries,
      );
      if (CloudFolderListing.fromJson(listing.toJson()) == null) {
        throw StateError('folder listing is invalid or too large');
      }
      final updated = row.copyWith(
        folderName: folderName,
        listingRevision: nextRevision,
        listingJson: listing.toJson(),
      );
      // Prepare/seal, persist the exact replacement, then publish it. No
      // provisional row is visible to the UI or other registry writers.
      // Keep the prior live listing available until the commit succeeds.
      await hosted.host.setListing(
        listing,
        beforePublish: () async {
          _requireOpen();
          // Even if a storage write returns an ambiguous error, a subsequent
          // attempt must advance beyond the revision we tried to persist.
          // A validation/sealing refusal has not attempted a write.
          hosted.attemptedRevision = nextRevision;
          await _persistFolderRefresh(shareId, updated);
        },
      );
      _folderRows[shareId] = updated;
      hosted.row = updated;
      return true;
    });
  }

  Future<bool> revokeFolderShare(String shareId) async =>
      (await revokeFolderShareWithStatus(shareId)).revoked;

  Future<CloudShareRevocationResult> revokeFolderShareWithStatus(
    String shareId,
  ) => _revokeLocally(shareId, folder: true);

  /// Finalize the withdrawal of a share owned by the durable public
  /// directory record. The registry may have already pruned an expired
  /// folder during restore. Still persist a tombstone: absence alone does
  /// not establish withdrawal, particularly if the system clock changes.
  Future<bool> revokePublishedFolderShare(String shareId) async {
    try {
      final bytes = base64Url.decode(base64Url.normalize(shareId));
      if (bytes.length != 32 || _base64(bytes) != shareId) return false;
    } catch (_) {
      return false;
    }
    return (await _revokeLocally(
      shareId,
      folder: true,
      publishedDirectory: true,
    )).revoked;
  }

  Future<CloudShareRevocationResult> _revokeLocally(
    String shareId, {
    required bool folder,
    bool publishedDirectory = false,
  }) async {
    await start();
    return _serialized(() async {
      _requireOpen();
      try {
        await _recoverPendingRegistryCreations();
        await _recoverPendingEventWrite();
      } catch (_) {
        return const CloudShareRevocationResult(revoked: false);
      }
      final alreadyWithdrawn = _events[shareId]?.payload['deleted'] == true;
      if (!alreadyWithdrawn) {
        final exists = folder
            ? _folderRows.containsKey(shareId)
            : _rows.containsKey(shareId);
        final mayFinalizePrunedFolder =
            publishedDirectory && folder && !_rows.containsKey(shareId);
        if ((!exists && !mayFinalizePrunedFolder) ||
            !await _recordCapabilityEvent(shareId, deleted: true)) {
          return const CloudShareRevocationResult(revoked: false);
        }
      }
      // The confirmed tombstone is the authority. A stale registry row
      // cannot re-host this link after a restart. A cache or scrub failure
      // must not turn the already completed withdrawal into a false failure.
      _withdrawCommittedShare(shareId);
      await _repairRegistryCaches();
      return CloudShareRevocationResult(
        revoked: true,
        cleanupPending: folder
            ? _folderRegistryDirty
            : _fileRegistryDirty || _shareScrubPending,
      );
    });
  }

  /// Anonymously fetch the current listing of a shared folder from its link.
  Future<CloudFolderListing> fetchFolderListing(String link) async {
    _requireOpen();
    await start();
    final parsed = await CloudCapabilityCodec.parseLink(link);
    if (parsed is! ParsedCloudFolderLink) {
      throw StateError('not a folder link');
    }
    final capability = parsed.capability;
    if (capability.expiresAtMs <= _now().millisecondsSinceEpoch) {
      throw StateError('folder capability expired');
    }
    return _listingFlights.putIfAbsent(link, () {
      late final Future<CloudFolderListing> work;
      work = _publicLinkTasks
          .runRequired(() async {
            final listing = await _withFolderClient(
              capability,
              (client) => client.fetchListing(),
            );
            _requireOpen();
            return listing;
          })
          .whenComplete(() {
            if (identical(_listingFlights[link], work)) {
              _listingFlights.remove(link);
            }
          });
      return work;
    });
  }

  /// Anonymously fetch ONE file from a shared folder and commit it to the
  /// deniable content store, returning the synthetic per-file capability so
  /// the caller can adopt it into the cloud index via [CloudService].
  Future<CloudCapability> downloadFolderFile(
    String link,
    CloudFolderListingEntry entry,
  ) async {
    await start();
    final parsed = await CloudCapabilityCodec.parseLink(link);
    if (parsed is! ParsedCloudFolderLink) {
      throw StateError('not a folder link');
    }
    final capability = parsed.capability;
    if (capability.expiresAtMs <= _now().millisecondsSinceEpoch) {
      throw StateError('folder capability expired');
    }
    final fileCapability = CloudCapabilityCodec.folderFileCapability(
      capability,
      entry,
    );
    final manifest = fileCapability.manifest;
    return _receiveContent(
      fileCapability,
      crypto.sha256.convert(utf8.encode(link)).toString(),
      // Keep only one piece in memory while fetching into the shared store.
      () => _withFolderClient(
        capability,
        (client) => client.fetchFileStreaming(
          entry,
          (piece, bytes) => _storeDownloadedPiece(manifest, piece, bytes),
          hasVerifiedPiece: (piece) => _hasVerifiedPiece(manifest, piece),
        ),
      ),
    );
  }

  void _requireOpen() {
    if (_closed) {
      throw StateError('the cloud service for this identity has been closed');
    }
  }

  Future<T> _contentProbe<T>(Object key, Future<T> Function() read) async {
    _requireOpen();
    final value = await _contentReads.read(
      key,
      read,
      contentProbeTimeout,
      onClosed: () => throw StateError('cloud service closed'),
    );
    _requireOpen();
    return value;
  }

  Future<bool> _hasCompleteVerifiedCopy(ContentManifest manifest) async {
    _requireOpen();
    if (!await _contentProbe((
          'has',
          manifest.contentId,
        ), () => _storage.hasFile(manifest.contentId)) ||
        await _contentProbe((
              'size',
              manifest.contentId,
            ), () => _storage.fileSize(manifest.contentId)) !=
            manifest.size) {
      return false;
    }
    for (var piece = 0; piece < manifest.pieceCount; piece++) {
      if (!await _hasVerifiedPiece(manifest, piece)) return false;
    }
    return true;
  }

  Future<bool> _hasVerifiedPiece(ContentManifest manifest, int piece) async {
    _requireOpen();
    final bytes = await _contentProbe(
      (
        'piece',
        manifest.contentId,
        piece * manifest.pieceSize,
        manifest.pieceLength(piece),
      ),
      () => _storage.readFileRange(
        manifest.contentId,
        piece * manifest.pieceSize,
        manifest.pieceLength(piece),
      ),
    );
    return bytes != null && manifest.verifyPiece(piece, bytes);
  }

  Future<void> _storeDownloadedPiece(
    ContentManifest manifest,
    int piece,
    Uint8List bytes,
  ) async {
    _requireOpen();
    await _storage.storeVerifiedFilePiece(manifest, piece, bytes);
    if (!await _hasVerifiedPiece(manifest, piece)) {
      throw StateError('stored capability piece failed verification');
    }
  }

  Future<void> _publishDownloadedManifest(ContentManifest manifest) async {
    // Payloads belong to the shared content store. Leave verified pieces in
    // place on failure so a retry or another consumer can use them.
    _requireOpen();
    if (!await _contentProbe((
          'has',
          manifest.contentId,
        ), () => _storage.hasFile(manifest.contentId)) ||
        await _contentProbe((
              'size',
              manifest.contentId,
            ), () => _storage.fileSize(manifest.contentId)) !=
            manifest.size) {
      throw StateError('stored capability file is incomplete');
    }
    final id = '$_manifestPrefix${manifest.contentId}';
    final existing = await _contentProbe((
      'manifest',
      id,
    ), () => _storage.loadFile(id));
    if (existing != null &&
        _decodeManifest(existing)?.contentId == manifest.contentId) {
      return;
    }
    _requireOpen();
    await _storage.storeFile(
      id,
      Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
      name: 'cloud-manifest',
    );
  }

  Future<T> _withFolderClient<T>(
    CloudFolderCapability capability,
    Future<T> Function(CloudFolderShareClient client) body,
  ) => _withReturnEndpoint((endpoint, incoming) {
    final client = CloudFolderShareClient(
      capability: capability,
      returnServicePublicKey: endpoint.servicePublicKey,
      returnAppId: endpoint.appId,
      returnEndpointId: endpoint.endpointId,
      incoming: incoming,
      send: (data) {
        _requireOpen();
        return endpoint.sendAnonymous(
          servicePublicKey: capability.servicePublicKey,
          targetAppId: capability.appId,
          targetEndpointId: capability.endpointId,
          data: data,
        );
      },
      timeout: _folderClientTimeout,
      randomBytes: _randomBytes,
    );
    return body(client);
  });

  Future<T> _withReturnEndpoint<T>(
    Future<T> Function(
      CloudCapabilityEndpointPort endpoint,
      Stream<Uint8List> incoming,
    )
    read,
  ) => _returnEndpoints.run(
    network: _network,
    endpointId: _returnEndpointId,
    randomBytes: _randomBytes,
    read: read,
  );

  Future<String?> _primaryRegistrySnapshot(String fileId) => _metadataTasks
      .runRequired(() => _readPrimaryMetadata(_storage, fileId))
      .timeout(const Duration(seconds: 5));

  Future<void> _stageFileCreation(
    _RegistryRow row,
    CloudCapability capability,
  ) async {
    final before = await _primaryRegistrySnapshot(_registryFile);
    if (_metadataList(
      before,
    ).any((value) => _RegistryRow.parse(value) == null)) {
      throw const FormatException('cloud file share registry row');
    }
    _requireOpen();
    final after = jsonEncode([
      for (final current in _rows.values) current.toJson(),
      row.toJson(),
    ]);
    try {
      await _saveConfirmedMetadata(_registryFile, after);
    } catch (_) {
      _pendingFileCreate = (
        before: before,
        after: after,
        row: row,
        capability: capability,
      );
      _scheduleRestoreReconcile();
      rethrow;
    }
    _fileRegistryDirty = false;
  }

  Future<void> _stageFolderCreation(
    _FolderRegistryRow row,
    CloudFolderCapability capability,
  ) async {
    final before = await _primaryRegistrySnapshot(_folderRegistryFile);
    if (_metadataList(
      before,
    ).any((value) => _FolderRegistryRow.parse(value) == null)) {
      throw const FormatException('cloud folder share registry row');
    }
    _requireOpen();
    final after = jsonEncode([
      for (final current in _folderRows.values) current.toJson(),
      row.toJson(),
    ]);
    try {
      await _saveConfirmedMetadata(_folderRegistryFile, after);
    } catch (_) {
      _pendingFolderCreate = (
        before: before,
        after: after,
        row: row,
        capability: capability,
      );
      _scheduleRestoreReconcile();
      rethrow;
    }
    _folderRegistryDirty = false;
  }

  /// Resolve an unacknowledged creation before another registry mutation.
  /// Compare the actual primary snapshot, not a stale legacy fallback.
  Future<void> _recoverPendingRegistryCreations() async {
    if (_pendingFileCreate case final pending?) {
      final actual = await _primaryRegistrySnapshot(_registryFile);
      if (actual != pending.before && actual != pending.after) {
        throw StateError('file share registry changed during creation');
      }
      _pendingFileCreate = null;
      if (actual == pending.before) {
        final key = _shareKey(pending.capability.shareId);
        _hostLifetimes.remove(key);
        _forgetBootDeadline(key);
      }
      if (actual == pending.after) {
        final key = _shareKey(pending.capability.shareId);
        _fileRegistryDirty = false;
        if (_events[key]?.payload['deleted'] == true ||
            !_hostLifetimeValid(key, pending.capability.expiresAtMs)) {
          _fileRegistryDirty = true;
          if (!_events.containsKey(key)) _hostLifetimes.remove(key);
        } else if (!_closed) {
          _rows[key] = pending.row;
          _capabilities[key] = pending.capability;
          _recoveredFileCreations.add(key);
          _scheduleHostRecovery();
        }
      }
    }
    if (_pendingFolderCreate case final pending?) {
      final actual = await _primaryRegistrySnapshot(_folderRegistryFile);
      if (actual != pending.before && actual != pending.after) {
        throw StateError('folder share registry changed during creation');
      }
      _pendingFolderCreate = null;
      if (actual == pending.before) {
        final key = _shareKey(pending.capability.shareId);
        _hostLifetimes.remove(key);
        _forgetBootDeadline(key);
      }
      if (actual == pending.after) {
        final key = _shareKey(pending.capability.shareId);
        _folderRegistryDirty = false;
        if (_events[key]?.payload['deleted'] == true ||
            !_hostLifetimeValid(key, pending.capability.expiresAtMs)) {
          _folderRegistryDirty = true;
          if (!_events.containsKey(key)) _hostLifetimes.remove(key);
        } else if (!_closed) {
          _folderRows[key] = pending.row;
          _folderCaps[key] = pending.capability;
          _recoveredFolderCreations.add(key);
          _scheduleHostRecovery();
        }
      }
    }
  }

  void _retireProvisionalEndpoint(int endpointId) {
    final endpoint = _provisionalEndpoints.remove(endpointId);
    if (endpoint == null) return;
    unawaited(
      _retireEndpoint(
        endpointId,
        endpoint.close,
      ).catchError((Object _, StackTrace _) {}),
    );
  }

  Future<void> _saveFolderRows() async {
    if (_pendingFolderCreate != null) {
      throw StateError('folder share creation is not yet confirmed');
    }
    _folderRegistryDirty = true;
    await _saveConfirmedMetadata(
      _folderRegistryFile,
      jsonEncode([for (final row in _folderRows.values) row.toJson()]),
    );
    _folderRegistryDirty = false;
  }

  /// Commit a staged replacement without mutating the current registry.
  Future<void> _persistFolderRefresh(
    String shareId,
    _FolderRegistryRow updated,
  ) async {
    if (_pendingFolderCreate != null) {
      throw StateError('folder share creation is not yet confirmed');
    }
    await _saveConfirmedMetadata(
      _folderRegistryFile,
      jsonEncode([
        for (final entry in _folderRows.entries)
          (entry.key == shareId ? updated : entry.value).toJson(),
      ]),
    );
    _folderRegistryDirty = false;
  }

  /// An exact primary-file readback can settle a lost write acknowledgement.
  /// A missing, unreadable or different snapshot cannot.
  Future<void> _saveConfirmedMetadata(String fileId, String value) async {
    try {
      await _saveMetadata(fileId, value);
    } catch (error, stack) {
      final expected = utf8.encode(value);
      try {
        final actual = await _metadataTasks
            .runRequired(
              () => _storage.loadFile(fileId, maxBytes: expected.length),
            )
            .timeout(const Duration(seconds: 5));
        if (actual != null && _equal(actual, expected)) return;
      } catch (_) {
        // Uncertain readback does not authorize publication.
      }
      Error.throwWithStackTrace(error, stack);
    }
  }

  /// Download one bearer capability into the deniable content store. The
  /// requester publishes only a temporary random return service; neither side
  /// learns the other's sovereign node id. Pieces are committed only after
  /// every AEAD chunk and the manifest hash verify.
  Future<CloudCapability> download(String link) async {
    _requireOpen();
    await start();
    final capability = await CloudCapabilityCodec.parse(link);
    if (capability.expiresAtMs <= _now().millisecondsSinceEpoch) {
      throw StateError('cloud capability expired');
    }
    return _receiveContent(
      capability,
      crypto.sha256.convert(utf8.encode(link)).toString(),
      () => _downloadFilePieces(capability),
    );
  }

  Future<CloudCapability> _receiveContent(
    CloudCapability capability,
    String authority,
    Future<void> Function() receivePieces,
  ) {
    final manifest = capability.manifest;
    final key = jsonEncode([
      authority,
      manifest.contentId,
      manifest.name,
      capability.mime,
      capability.revision,
    ]);
    return _receivingContent.putIfAbsent(key, () {
      late final Future<CloudCapability> work;
      work = _publicLinkTasks
          .runRequired(() async {
            if (!await _hasCompleteVerifiedCopy(manifest)) {
              if (manifest.pieceCount == 0) {
                _requireOpen();
                await _storage.storeFile(
                  manifest.contentId,
                  Uint8List(0),
                  name: manifest.name,
                );
              } else {
                await receivePieces();
              }
            }
            await _publishDownloadedManifest(manifest);
            _requireOpen();
            return capability;
          })
          .whenComplete(() {
            if (identical(_receivingContent[key], work)) {
              _receivingContent.remove(key);
            }
          });
      return work;
    });
  }

  Future<void> _downloadFilePieces(
    CloudCapability capability,
  ) => _withReturnEndpoint((endpoint, incoming) async {
    final manifest = capability.manifest;
    final responses = incoming
        .map(_PieceResponse.parse)
        .where(
          (response) =>
              response != null && _equal(response.shareId, capability.shareId),
        )
        .cast<_PieceResponse>();
    for (var piece = 0; piece < manifest.pieceCount; piece++) {
      if (await _hasVerifiedPiece(manifest, piece)) continue;
      final clearPiece = BytesBuilder(copy: false);
      final chunks = CloudCapabilityCodec.chunkCount(capability, piece);
      for (var chunk = 0; chunk < chunks; chunk++) {
        Uint8List? clear;
        Object? lastError;
        for (var attempt = 0; attempt < 5 && clear == null; attempt++) {
          _requireOpen();
          final nonce = _randomBytes(16);
          final request = _PieceRequest.create(
            capability: capability,
            returnServicePublicKey: endpoint.servicePublicKey,
            returnAppId: endpoint.appId,
            returnEndpointId: endpoint.endpointId,
            pieceIndex: piece,
            chunkIndex: chunk,
            nonce: nonce,
          );
          // The timeout clock starts here, BEFORE our own sendAnonymous
          // below — and over the anonymous onion path that request-send
          // alone builds a rendezvous circuit that can take ~5 s, leaving
          // the host's reply (another ~5 s circuit build + return traversal)
          // no room inside a tight window. Budget for BOTH legs of the
          // onion round-trip so a slow-but-delivered reply still matches.
          final replies = StreamIterator(
            responses.where(
              (response) =>
                  response.pieceIndex == piece &&
                  response.chunkIndex == chunk &&
                  _equal(response.nonce, nonce),
            ),
          );
          final pending = replies.moveNext().timeout(_fileClientTimeout);
          pending.ignore();
          try {
            var sendSettled = false;
            try {
              await endpoint
                  .sendAnonymous(
                    servicePublicKey: capability.servicePublicKey,
                    targetAppId: capability.appId,
                    targetEndpointId: capability.endpointId,
                    data: request.encode(),
                  )
                  .timeout(_fileClientTimeout);
              sendSettled = true;
            } finally {
              if (!sendSettled &&
                  endpoint is _ReturnSendOwner &&
                  endpoint.hasPending) {
                endpoint.stalled = true;
              }
            }
            if (!await pending) {
              lastError = StateError('capability reply stream closed');
              break;
            }
            _requireOpen();
            clear = await CloudCapabilityCodec.openChunk(
              capability: capability,
              pieceIndex: piece,
              chunkIndex: chunk,
              sealed: replies.current.sealed,
            );
          } catch (error) {
            _requireOpen();
            if (endpoint is _ReturnSendOwner && endpoint.stalled) rethrow;
            lastError = error;
          } finally {
            nonce.fillRange(0, nonce.length, 0);
            await replies.cancel();
          }
        }
        if (clear == null) {
          throw StateError('capability chunk unavailable: $lastError');
        }
        clearPiece.add(clear);
      }
      final bytes = clearPiece.toBytes();
      if (!manifest.verifyPiece(piece, bytes)) {
        throw StateError('capability piece hash mismatch');
      }
      await _storeDownloadedPiece(manifest, piece, bytes);
    }
  });

  Future<void> _host(
    _RegistryRow row,
    CloudCapability capability, {
    int? providerSlot,
  }) => _restoreHost(
    capability.endpointId,
    () => _hostNow(row, capability, providerSlot: providerSlot),
  );

  Future<void> _hostNow(
    _RegistryRow row,
    CloudCapability capability, {
    int? providerSlot,
  }) async {
    if (!_validProviderEndpoint(capability.endpointId)) {
      throw StateError('capability provider endpoint is out of range');
    }
    final seed = _decode32(row.seed);
    CloudCapabilityEndpointPort? endpoint;
    try {
      final slot = providerSlot ?? await _providerSlot();
      endpoint = await _hostNew(
        identitySeed: seed,
        alias: row.alias,
        endpointId: capability.endpointId,
        providerSlot: slot,
      );
      if (!_equal(endpoint.servicePublicKey, capability.servicePublicKey) ||
          !_equal(endpoint.appId, capability.appId) ||
          endpoint.endpointId != capability.endpointId) {
        throw StateError('capability registry endpoint mismatch');
      }
      final key = _shareKey(capability.shareId);
      if (_closed ||
          !identical(_rows[key], row) ||
          _events[key]?.payload['deleted'] == true) {
        throw StateError('share changed during restore');
      }
      final hosted = _HostedShare(
        row,
        capability,
        endpoint,
        slot,
        _hostLifetime(key, capability.expiresAtMs),
      );
      _listen(hosted);
      await _install(_shareKey(capability.shareId), hosted);
    } catch (_) {
      await endpoint?.close();
      rethrow;
    } finally {
      seed.fillRange(0, seed.length, 0);
    }
  }

  void _listen(_HostedShare share) {
    share.streamReady = true;
    share.subscription = share.endpoint.messages.listen(
      (data) => unawaited(_serve(share, data)),
      onError: (Object error, StackTrace stack) =>
          _fileHostLost(share, error, stack),
      onDone: () => _fileHostLost(
        share,
        StateError('file share endpoint stream ended'),
        StackTrace.current,
      ),
    );
  }

  void _fileHostLost(_HostedShare share, Object error, StackTrace stack) {
    share.streamReady = false;
    final key = _shareKey(share.capability.shareId);
    if (_closed || !identical(_shares[key], share)) return;
    _shares.remove(key);
    _recordCloudFailure('cloud-file-host-stream', error, stack);
    unawaited(
      _retireEndpoint(
        share.endpoint.endpointId,
        share.close,
      ).catchError((Object _, StackTrace _) {}),
    );
    _scheduleHostRecovery();
  }

  void _listenFolder(_HostedFolderShare share) {
    share.streamReady = true;
    share.subscription = share.endpoint.messages.listen(
      (data) => unawaited(share.host.serve(data)),
      onError: (Object error, StackTrace stack) =>
          _folderHostLost(share, error, stack),
      onDone: () => _folderHostLost(
        share,
        StateError('folder share endpoint stream ended'),
        StackTrace.current,
      ),
    );
  }

  void _folderHostLost(
    _HostedFolderShare share,
    Object error,
    StackTrace stack,
  ) {
    share.streamReady = false;
    final key = _shareKey(share.capability.shareId);
    if (_closed || !identical(_folderShares[key], share)) return;
    _folderShares.remove(key);
    _recordCloudFailure('cloud-folder-host-stream', error, stack);
    unawaited(
      _retireEndpoint(
        share.endpoint.endpointId,
        share.close,
      ).catchError((Object _, StackTrace _) {}),
    );
    _scheduleHostRecovery();
  }

  Future<void> _serve(_HostedShare share, Uint8List wire) async {
    // Every malformed, unauthorized, expired, revoked, unavailable or failed
    // request follows the same silent path. Never emit a read/existence oracle.
    try {
      if (!_canServe(share) ||
          !identical(_shares[_shareKey(share.capability.shareId)], share)) {
        return;
      }
      final request = _PieceRequest.parse(wire);
      if (request == null ||
          !_equal(request.shareId, share.capability.shareId)) {
        return;
      }
      final expectedMac = CloudCapabilityCodec.requestMac(
        capability: share.capability,
        returnServicePublicKey: request.returnServicePublicKey,
        returnAppId: request.returnAppId,
        returnEndpointId: request.returnEndpointId,
        pieceIndex: request.pieceIndex,
        chunkIndex: request.chunkIndex,
        requestNonce: request.nonce,
      );
      if (!_equal(expectedMac, request.mac)) return;
      // AFTER the MAC, never before: a gate ahead of authorization lets anyone
      // who can reach the endpoint fill the queue with garbage, and the
      // authorized requests become the ones refused.
      await share.admission.run(() => _answer(share, request));
    } catch (_) {}
  }

  bool _canServe(_HostedShare share) =>
      !_closed &&
      share.streamReady &&
      !share.admission.isClosed &&
      _now().millisecondsSinceEpoch < share.capability.expiresAtMs &&
      share.lifetime.valid;

  /// Read the asked-for chunk, seal it, and send it back down a return circuit.
  ///
  /// Split out of [_serve] so the bounded part is exactly the expensive part.
  /// Answering is what costs: the request is a couple of hundred bytes and the
  /// reply is a full anonymous round trip, so an unbounded `unawaited` per
  /// inbound datagram let one holder of a valid capability turn tiny requests
  /// into as many onion circuits as it cared to ask for.
  Future<void> _answer(_HostedShare share, _PieceRequest request) async {
    if (!_canServe(share)) return;
    final length = CloudCapabilityCodec.chunkLength(
      share.capability,
      request.pieceIndex,
      request.chunkIndex,
    );
    final offset =
        request.pieceIndex * share.capability.manifest.pieceSize +
        request.chunkIndex * CloudCapabilityCodec.publicChunkBytes;
    final clear = await _storage.readFileRange(
      share.row.contentId,
      offset,
      length,
    );
    if (!_canServe(share) || clear == null || clear.length != length) return;
    final sealed = await CloudCapabilityCodec.sealChunk(
      capability: share.capability,
      pieceIndex: request.pieceIndex,
      chunkIndex: request.chunkIndex,
      clear: clear,
    );
    final response = _PieceResponse(
      shareId: share.capability.shareId,
      pieceIndex: request.pieceIndex,
      chunkIndex: request.chunkIndex,
      nonce: request.nonce,
      sealed: sealed,
    ).encode();
    if (!_canServe(share)) return;
    await share.endpoint.sendAnonymous(
      servicePublicKey: request.returnServicePublicKey,
      targetAppId: request.returnAppId,
      targetEndpointId: request.returnEndpointId,
      data: response,
    );
  }

  Future<void> _saveCurrentRows() async {
    if (_pendingFileCreate != null) {
      throw StateError('file share creation is not yet confirmed');
    }
    _fileRegistryDirty = true;
    await _saveConfirmedMetadata(
      _registryFile,
      jsonEncode([for (final row in _rows.values) row.toJson()]),
    );
    _fileRegistryDirty = false;
  }

  void _recordCloudFailure(String kind, Object error, StackTrace stack) {
    if (_closed) return;
    errorJournal.record(
      kind: kind,
      error: error,
      stack: stack,
      atMs: _now().millisecondsSinceEpoch,
    );
  }

  /// The registries are a cache of committed history, plus local links for
  /// which history has not yet been recorded. Retry a failed cache write
  /// without pretending a committed history update was undone.
  Future<void> _repairRegistryCaches() async {
    await _saveBootDeadlines();
    var failed = false;
    if (!_closed && _fileRegistryDirty) {
      try {
        await _saveCurrentRows();
      } catch (error, stack) {
        failed = true;
        _recordCloudFailure('cloud-file-registry-write', error, stack);
      }
    }
    if (!_closed && _folderRegistryDirty) {
      try {
        await _saveFolderRows();
      } catch (error, stack) {
        failed = true;
        _recordCloudFailure('cloud-folder-registry-write', error, stack);
      }
    }
    if (!_closed && _shareScrubPending && !_fileRegistryDirty) {
      try {
        await _metadataTasks.runRequired(_storage.scrubDeleted);
        _shareScrubPending = false;
      } catch (error, stack) {
        failed = true;
        _recordCloudFailure('cloud-share-scrub', error, stack);
      }
    }
    if (failed) _scheduleRestoreReconcile();
  }

  int _nextTimestamp() {
    final now = _now().millisecondsSinceEpoch;
    _lastTimestamp = now > _lastTimestamp ? now : _lastTimestamp + 1;
    return _lastTimestamp;
  }

  Future<List<DeviceSyncEvent>> _readEvents() async {
    final raw = await _loadMetadata(_eventsFile, _eventsSetting);
    return _decodeLocalEvents(raw);
  }

  static bool _sameEventSnapshot(
    Map<String, DeviceSyncEvent> left,
    Map<String, DeviceSyncEvent> right,
  ) =>
      left.length == right.length &&
      left.entries.every(
        (entry) => right[entry.key]?.toBody() == entry.value.toBody(),
      );

  void _installEventSnapshot(Map<String, DeviceSyncEvent> snapshot) {
    _events
      ..clear()
      ..addAll(snapshot);
    for (final event in _events.values) {
      if (event.tsMs > _lastTimestamp) _lastTimestamp = event.tsMs;
    }
  }

  Future<void> _commitEventSnapshot(
    Map<String, DeviceSyncEvent> snapshot,
  ) async {
    if (_sameEventSnapshot(snapshot, _events)) return;
    try {
      await _saveConfirmedMetadata(
        _eventsFile,
        jsonEncode([for (final event in snapshot.values) event.toBody()]),
      );
    } catch (_) {
      _pendingEventWrite = snapshot;
      rethrow;
    }
    _installEventSnapshot(snapshot);
    _pendingEventWrite = null;
  }

  /// Before another history write, distinguish an actual commit from a
  /// refused one. If storage is still unreadable, do not overwrite either
  /// possible snapshot with a guess.
  Future<void> _recoverPendingEventWrite() async {
    final attempted = _pendingEventWrite;
    if (attempted == null) return;
    final disk = {
      for (final event in await _readEvents().timeout(
        const Duration(seconds: 5),
      ))
        event.key: event,
    };
    if (_sameEventSnapshot(disk, _events)) {
      _pendingEventWrite = null;
      return;
    }
    if (!_sameEventSnapshot(disk, attempted)) {
      throw StateError('cloud share history changed during an uncertain write');
    }
    _installEventSnapshot(disk);
    _pendingEventWrite = null;
    if (_closed) return;
    await _applyCommittedEvents(providerSlot: _sync == null ? 0 : null);
    _scheduleRestoreReconcile();
  }

  /// Record a local capability event before publishing it to sibling
  /// devices. A refusal leaves the previous confirmed history intact.
  Future<bool> _recordCapabilityEvent(
    String shareId, {
    required bool deleted,
    _RegistryRow? row,
  }) async {
    try {
      await _recoverPendingEventWrite();
      _requireOpen();
      final event = DeviceSyncEvent(
        kind: DeviceSyncKind.cloudCapability,
        key: shareId,
        tsMs: _nextTimestamp(),
        payload: {
          'deleted': deleted,
          if (!deleted && row != null) 'row': row.toJson(),
        },
      );
      await _commitEventSnapshot({..._events, shareId: event});
      _postEventOnce(event);
      return true;
    } catch (_) {
      return false;
    }
  }

  void _postEventOnce(DeviceSyncEvent event) {
    final sync = _sync;
    if (sync == null || _closed) return;
    final key = event.toBody();
    if (!_eventPosts.add(key)) return;
    unawaited(
      Future<bool>.sync(() => sync.post(event))
          .then<void>(
            (ok) {
              if (!ok) _scheduleRestoreReconcile();
            },
            onError: (Object error, StackTrace stack) {
              _recordCloudFailure('cloud-capability-post', error, stack);
              _scheduleRestoreReconcile();
            },
          )
          .whenComplete(() => _eventPosts.remove(key)),
    );
  }

  Future<void> _reconcileSync({bool background = false}) {
    if (_closed || _sync == null) return Future.value();
    if (_syncReconcile case final active?) {
      _syncReconcilePending = true;
      return active;
    }
    _syncReconcilePending = false;
    var failed = false;
    return _syncReconcile = _readAndReconcile(background: background)
        .then<void>(
          (_) {},
          onError: (Object error, StackTrace stack) {
            failed = true;
            _recordCloudFailure('cloud-capability-reconcile', error, stack);
          },
        )
        .whenComplete(() {
          _syncReconcile = null;
          if (_closed) return;
          if (failed) {
            _scheduleRestoreReconcile();
          } else if (_syncReconcilePending) {
            _syncTimer?.cancel();
            _syncTimer = Timer(
              const Duration(milliseconds: 250),
              () => unawaited(_reconcileSync(background: true)),
            );
          }
        });
  }

  Future<void> _readAndReconcile({required bool background}) async {
    final sync = _sync!;
    final remote = await _contentReads.read(
      'sync-records',
      sync.records,
      const Duration(seconds: 2),
      onClosed: () => <DeviceSyncRecord>[],
    );
    if (_closed) return;
    int? providerSlot;
    try {
      providerSlot = await _providerSlot();
    } on TimeoutException {
      if (!_closed) _scheduleRestoreReconcile();
    } catch (_) {
      // No slot is available until the roster changes.
    }
    Future<void> apply() async {
      if (_closed) return;
      await _absorbCapabilityEvents(
        [
          for (final record in remote)
            if (record.event.kind == DeviceSyncKind.cloudCapability)
              record.event,
        ],
        providerSlot: providerSlot,
        deferHosting: background,
      );
      final remoteBodies = {
        for (final record in remote)
          if (record.event.kind == DeviceSyncKind.cloudCapability)
            record.event.toBody(),
      };
      for (final event in _events.values) {
        if (!remoteBodies.contains(event.toBody())) _postEventOnce(event);
      }
    }

    if (background) {
      await _serialized(apply);
      // Registration and descriptor withdrawal can wait on the network.
      // The history is already durable, so do not hold the metadata lane.
      await _reconcileHosts(providerSlot);
    } else {
      await apply();
    }
  }

  /// Fold [incoming] into the registry and act on what wins.
  ///
  /// Extracted from [_reconcileSync] so an offline archive lands by exactly the
  /// same path a sibling device's rows do (report27 X08) — including resuming
  /// the hosting of a share that is still live, which is what lets a restored
  /// device revoke it. The caller decides where the rows came from; this does
  /// not need a sync port and works on a device that has none yet.
  Future<void> _absorbCapabilityEvents(
    Iterable<DeviceSyncEvent> incoming, {
    int? providerSlot,
    bool deferHosting = false,
  }) async {
    await _recoverPendingRegistryCreations();
    await _recoverPendingEventWrite();
    if (_closed) return;
    final valid = <DeviceSyncEvent>[];
    for (final event in incoming) {
      if (event.kind != DeviceSyncKind.cloudCapability || event.key.isEmpty) {
        continue;
      }
      if (_events[event.key]?.toBody() == event.toBody()) continue;
      if (event.payload['deleted'] == true ||
          await _resolveFileEvent(event) != null) {
        valid.add(event);
      }
    }
    if (_closed) return;
    final folded = foldDeviceSync([..._events.values, ...valid]);
    final snapshot = Map<String, DeviceSyncEvent>.of(_events);
    for (final entry in folded.entries) {
      final key = entry.key.$2;
      if (entry.key.$1 != DeviceSyncKind.cloudCapability) continue;
      if (!snapshot.containsKey(key) &&
          snapshot.length >= maxShareHistory &&
          !_rows.containsKey(key) &&
          !_folderRows.containsKey(key) &&
          !_restoringFolderKeys.contains(key)) {
        continue;
      }
      snapshot[key] = entry.value;
    }
    // Commit the event authority before changing local rows or hosts. A
    // failed event write is a retry, not an already-applied sync operation.
    await _commitEventSnapshot(snapshot);
    if (_closed) return;
    await _applyCommittedEvents(
      providerSlot: providerSlot,
      deferHosting: deferHosting,
    );
    if (!_closed) await _recordMissingFileEvents();
  }

  static Future<(_RegistryRow, CloudCapability)?> _resolveFileEvent(
    DeviceSyncEvent event,
  ) async {
    if (event.payload['deleted'] != false) return null;
    final row = _RegistryRow.parse(event.payload['row']);
    if (row == null) return null;
    try {
      final capability = await CloudCapabilityCodec.parse(row.link);
      if (_shareKey(capability.shareId) != event.key ||
          row.contentId != capability.manifest.contentId ||
          !_validProviderEndpoint(capability.endpointId)) {
        return null;
      }
      return (row, capability);
    } catch (_) {
      return null;
    }
  }

  void _withdrawCommittedShare(String key) {
    _hostLifetimes.remove(key);
    _forgetBootDeadline(key);
    _restoringFolderKeys.remove(key);
    _recoveredFileCreations.remove(key);
    _recoveredFolderCreations.remove(key);
    if (_rows.remove(key) != null) {
      _fileRegistryDirty = true;
      _shareScrubPending = true;
    }
    _capabilities.remove(key);
    final file = _shares.remove(key);
    if (file != null) {
      unawaited(
        _retireEndpoint(
          file.endpoint.endpointId,
          file.close,
        ).catchError((Object _, StackTrace _) {}),
      );
    }
    if (_folderRows.remove(key) != null) _folderRegistryDirty = true;
    _folderCaps.remove(key);
    final folder = _folderShares.remove(key);
    if (folder != null) {
      unawaited(
        _retireEndpoint(
          folder.endpoint.endpointId,
          folder.close,
        ).catchError((Object _, StackTrace _) {}),
      );
    }
  }

  /// Make the in-memory rows agree with confirmed history. This step needs
  /// no network provider slot, so it also repairs local-only startup.
  Future<void> _mergeCommittedRows() async {
    for (final event in _events.values) {
      if (event.payload['deleted'] == true) {
        _withdrawCommittedShare(event.key);
      }
    }
    for (final event in _events.values) {
      if (_closed) return;
      final existing = _rows[event.key];
      if (existing != null && _fileEventMatches(event, existing)) continue;
      final resolved = await _resolveFileEvent(event);
      if (_closed) return;
      if (resolved == null) continue;
      final (row, capability) = resolved;
      final key = event.key;
      if (!_hostLifetimeValid(key, capability.expiresAtMs)) continue;
      final current = _rows[key];
      if (current == null &&
          _rows.length + _folderRows.length + _restoringFolderKeys.length >=
              maxActiveShares) {
        continue;
      }
      if (current != null && _sameRegistryRow(current, row)) continue;
      _rows[key] = row;
      _capabilities[key] = capability;
      _fileRegistryDirty = true;
      final old = _shares.remove(key);
      if (old != null) {
        final retirement = _retireEndpoint(old.endpoint.endpointId, old.close);
        unawaited(
          retirement.then<void>(
            (_) => _scheduleRestoreReconcile(),
            onError: (Object _, StackTrace _) => _scheduleRestoreReconcile(),
          ),
        );
      }
    }
  }

  Future<void> _applyCommittedEvents({
    int? providerSlot,
    bool deferHosting = false,
  }) async {
    await _mergeCommittedRows();
    if (_closed) return;
    await _repairRegistryCaches();
    if (deferHosting) return;
    await _reconcileHosts(providerSlot);
  }

  Future<void> _reconcileHosts(int? providerSlot) async {
    if (_closed || providerSlot == null) {
      _scheduleHostRecovery();
      return;
    }
    for (final entry in _rows.entries.toList()) {
      if (_closed) return;
      final key = entry.key;
      if (!identical(_rows[key], entry.value)) continue;
      final capability = _capabilities[key];
      if (capability == null) continue;
      if (!_hostLifetimeValid(key, capability.expiresAtMs)) continue;
      final hosted = _shares[key];
      if (hosted != null && hosted.providerSlot == providerSlot) continue;
      if (hosted != null) {
        _shares.remove(key);
        final retirement = _retireEndpoint(
          hosted.endpoint.endpointId,
          hosted.close,
        );
        try {
          await retirement.timeout(const Duration(milliseconds: 100));
        } catch (_) {
          unawaited(
            retirement.then<void>(
              (_) => _scheduleRestoreReconcile(),
              onError: (Object _, StackTrace _) => _scheduleRestoreReconcile(),
            ),
          );
          continue;
        }
      }
      if (_closed) return;
      if (!identical(_rows[key], entry.value) || _shares.containsKey(key)) {
        continue;
      }
      try {
        await _host(entry.value, capability, providerSlot: providerSlot);
      } catch (_) {}
    }
    await _restoreUnhostedFolders();
    _scheduleHostRecovery();
  }

  Future<void> _restoreUnhostedFiles() async {
    for (final entry in _rows.entries.toList()) {
      if (_closed) return;
      if (_shares.containsKey(entry.key) ||
          !identical(_rows[entry.key], entry.value)) {
        continue;
      }
      final capability = _capabilities[entry.key];
      if (capability == null) continue;
      if (!_hostLifetimeValid(entry.key, capability.expiresAtMs)) continue;
      try {
        await _host(entry.value, capability);
      } catch (_) {}
    }
  }

  Future<void> _restoreUnhostedFolders() async {
    for (final entry in _folderRows.entries.toList()) {
      if (_closed) return;
      if (_folderShares.containsKey(entry.key) ||
          !identical(_folderRows[entry.key], entry.value)) {
        continue;
      }
      final capability = _folderCaps[entry.key];
      if (capability == null) continue;
      if (!_hostLifetimeValid(entry.key, capability.expiresAtMs)) continue;
      final listing = CloudFolderListing.fromJson(entry.value.listingJson);
      if (listing == null) continue;
      try {
        await _hostFolder(entry.value, capability, listing);
      } catch (_) {}
    }
  }

  bool get _hasRetryableUnhostedShares {
    return _capabilities.entries.any(
          (entry) =>
              !_shares.containsKey(entry.key) &&
              _hostLifetimeValid(entry.key, entry.value.expiresAtMs) &&
              !_failedRetiringEndpoints.contains(entry.value.endpointId),
        ) ||
        _folderCaps.entries.any(
          (entry) =>
              !_folderShares.containsKey(entry.key) &&
              _hostLifetimeValid(entry.key, entry.value.expiresAtMs) &&
              !_failedRetiringEndpoints.contains(entry.value.endpointId),
        );
  }

  bool get _hasClockDeferredShares {
    final wall = _now().millisecondsSinceEpoch;
    return _capabilities.entries.any(
          (entry) =>
              !_shares.containsKey(entry.key) &&
              entry.value.expiresAtMs <= wall &&
              _retainCalendarRefused(entry.key, entry.value.expiresAtMs),
        ) ||
        _folderCaps.entries.any(
          (entry) =>
              !_folderShares.containsKey(entry.key) &&
              entry.value.expiresAtMs <= wall &&
              _retainCalendarRefused(entry.key, entry.value.expiresAtMs),
        );
  }

  /// An ordinary metadata lookup must not start a network wait merely to
  /// check a saved link. Retry missing hosts separately.
  void _scheduleHostRecovery() {
    if (_closed || _hostingRetryActive) return;
    if (_hostingRetryTimer != null) {
      if (!_hostingClockDeferredTimer || !_hasRetryableUnhostedShares) return;
      _hostingRetryTimer!.cancel();
      _hostingRetryTimer = null;
      _hostingClockDeferredTimer = false;
    }
    if (!_hasRetryableUnhostedShares) {
      _hostingRetryDelay = _restoreWait;
      if (_hasClockDeferredShares) {
        _hostingClockDeferredTimer = true;
        _hostingRetryTimer = Timer(const Duration(seconds: 30), () {
          _hostingRetryTimer = null;
          _hostingClockDeferredTimer = false;
          _scheduleHostRecovery();
        });
      }
      return;
    }
    _hostingRetryTimer = Timer(_hostingRetryDelay, () {
      _hostingRetryTimer = null;
      if (_closed) return;
      if (!_hasRetryableUnhostedShares) {
        _hostingRetryDelay = _restoreWait;
        _scheduleHostRecovery();
        return;
      }
      _hostingRetryActive = true;
      unawaited(
        _retryMissingHosts()
            .then<void>(
              (_) {},
              onError: (Object error, StackTrace stack) =>
                  _recordCloudFailure('cloud-host-retry', error, stack),
            )
            .whenComplete(() {
              _hostingRetryActive = false;
              if (_closed) return;
              _hostingRetryDelay = Duration(
                milliseconds: min(_hostingRetryDelay.inMilliseconds * 2, 30000),
              );
              _scheduleHostRecovery();
            }),
      );
    });
  }

  Future<void> _retryMissingHosts() async {
    if (_sync != null) {
      await _reconcileSync(background: true);
    } else {
      await _restoreUnhostedFiles();
      await _restoreUnhostedFolders();
    }
  }

  // ── The archive's half (report27 X08) ──────────────────────────────────

  @override
  bool claimsSyncKind(DeviceSyncKind kind) =>
      kind == DeviceSyncKind.cloudCapability;

  /// The share registry as the archive should carry it.
  ///
  /// These are grants: a copy of the archive is a copy of every live share.
  /// Carried anyway, and deliberately, because the alternative is worse — a
  /// restored device that cannot see what this identity shared cannot REVOKE
  /// it either, and the share goes on serving with nobody able to stop it.
  @override
  Future<List<DeviceSyncEvent>> archivableCloudEvents() => _contentReads.read(
    'archive-share-events',
    () => readLocalArchiveEvents(_storage, now: _now()),
    contentProbeTimeout,
    onClosed: () => throw StateError('cloud capability closed'),
  );

  /// Export only committed share records. Starting the service also restores
  /// network endpoints, which is neither necessary nor appropriate here.
  static Future<List<DeviceSyncEvent>> readLocalArchiveEvents(
    Storage storage, {
    DateTime? now,
  }) async {
    final raw = await _readMetadata(storage, _eventsFile, _eventsSetting);
    final events = _decodeLocalEvents(raw);
    final byKey = {for (final event in events) event.key: event};
    final rows = await _decodeFileRows(
      await _readMetadata(storage, _registryFile, _registrySetting),
      nowMs: (now ?? DateTime.now()).millisecondsSinceEpoch,
    );
    for (final (row, capability) in rows) {
      final event = byKey[_shareKey(capability.shareId)];
      if (event?.payload['deleted'] != true && !_fileEventMatches(event, row)) {
        // The rest of the archive can still be exported, but cannot claim
        // complete share history while a locally saved link is missing.
        throw StateError('saved cloud share history is incomplete');
      }
    }
    return events;
  }

  static List<DeviceSyncEvent> _decodeLocalEvents(String? raw) {
    final events = <DeviceSyncEvent>[];
    for (final row in _metadataList(raw)) {
      final event = row is String
          ? DeviceSyncEvent.fromBody(row, requireV1: true)
          : null;
      if (event == null ||
          event.kind != DeviceSyncKind.cloudCapability ||
          event.payload['deleted'] is! bool ||
          (event.payload['deleted'] == false &&
              _RegistryRow.parse(event.payload['row']) == null)) {
        throw const FormatException('cloud share event');
      }
      events.add(event);
    }
    final folded = foldDeviceSync(events).values.toList()
      ..sort((a, b) => b.tsMs.compareTo(a.tsMs));
    // The history limit throttles new shares. Revocation can legitimately
    // push an older history past it (e.g. previously created folders).
    // Preserve existing records instead of discarding older withdrawals.
    return folded;
  }

  @override
  Future<int> adoptArchivedCloudEvents(List<DeviceSyncEvent> events) async {
    if (_closed || events.isEmpty) return 0;
    await start();
    int? slot;
    try {
      slot = await _providerSlot();
    } catch (_) {}
    return _serialized(() async {
      if (_closed) return 0;
      final before = _events.length;
      await _absorbCapabilityEvents(events, providerSlot: slot);
      return _events.length - before;
    });
  }

  Future<String?> _loadMetadata(String fileId, String legacySetting) =>
      _metadataTasks.runRequired(
        () => _readMetadata(_storage, fileId, legacySetting),
      );

  static Future<String?> _readMetadata(
    Storage storage,
    String fileId,
    String legacySetting,
  ) async =>
      await _readPrimaryMetadata(storage, fileId) ??
      await storage.getSetting(legacySetting);

  static Future<String?> _readPrimaryMetadata(
    Storage storage,
    String fileId,
  ) async {
    final bytes = await storage.loadFile(fileId);
    if (bytes == null) {
      // A blob can be missing while its metadata (including size) remains.
      if (await storage.fileSize(fileId) != null ||
          await storage.hasFile(fileId)) {
        throw StateError('saved cloud share metadata is unreadable');
      }
      return null;
    }
    try {
      return utf8.decode(bytes);
    } on FormatException {
      throw const FormatException('cloud share metadata encoding');
    }
  }

  static List<dynamic> _metadataList(String? raw) {
    if (raw == null) return const [];
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      // Do not include the saved link or its metadata in diagnostics.
      throw const FormatException('cloud share metadata JSON');
    }
    if (decoded is! List) {
      throw const FormatException('cloud share metadata list');
    }
    return decoded;
  }

  Future<void> _saveMetadata(String fileId, String value) =>
      _metadataTasks.runRequired(
        () => _storage.storeFile(
          fileId,
          Uint8List.fromList(utf8.encode(value)),
          name: 'cloud-capability-metadata',
        ),
      );

  Future<int> _providerSlot() => _contentReads.read(
    'provider-slot',
    () => cloudProviderSlot(_sync),
    _restoreWait,
    onClosed: () => throw StateError('cloud capability closed'),
  );

  void _scheduleRestoreReconcile() {
    if (_closed || _sync == null) return;
    _syncTimer?.cancel();
    _syncTimer = Timer(
      _restoreWait,
      () => unawaited(_reconcileSync(background: true)),
    );
  }

  Future<T> _serialized<T>(Future<T> Function() body) {
    final result = _mutation.then((_) => body());
    _mutation = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  /// Install a hosted share, or close it if the service shut down while it was
  /// being set up.
  ///
  /// Every registration here happens after awaits — a provider slot, an onion
  /// registration, a listing seal — and `close` sweeps these maps exactly once.
  /// Anything that lands afterwards is a live endpoint nobody will ever close:
  /// it holds a provider slot and goes on answering, and no later reconcile
  /// exists to notice, because the service is closed. Returns whether it was
  /// installed; the caller's own bookkeeping is in-memory and going away with
  /// the service, so a refusal needs no unwinding beyond this.
  Future<bool> _install(String key, _HostedShare hosted) async {
    if (_closed || !hosted.streamReady) {
      await _retireEndpoint(hosted.endpoint.endpointId, hosted.close);
      _scheduleHostRecovery();
      return false;
    }
    _shares[key] = hosted;
    return true;
  }

  /// The folder twin of [_install]. Same race, same answer.
  Future<bool> _installFolder(String key, _HostedFolderShare hosted) async {
    if (_closed || !hosted.streamReady) {
      await _retireEndpoint(hosted.endpoint.endpointId, hosted.close);
      _scheduleHostRecovery();
      return false;
    }
    _folderShares[key] = hosted;
    return true;
  }

  Future<void> close() {
    if (_closing != null) return _awaitClose();
    final timing = devLogEnabled ? (Stopwatch()..start()) : null;
    final generation = devLogEnabled ? identityHashCode(this) : 0;
    devLog(() => 'xVeil[capability-close]: begin generation=$generation');
    _closed = true;
    _contentReads.close();
    _returnEndpoints.stopReceiving();
    final reads = _publicLinkTasks.close().then<void>(
      (_) => _returnEndpoints.drain(),
      onError: (Object _, StackTrace _) => _returnEndpoints.drain(),
    );
    _closing = Future.wait([reads, _close()]).then((_) {
      devLog(
        () =>
            'xVeil[capability-close]: done generation=$generation ${timing!.elapsedMilliseconds}ms',
      );
    });
    return _awaitClose();
  }

  Future<void> _awaitClose() => _closeWait ??= _closing!.timeout(
    serviceCloseTimeout,
    onTimeout: () {
      // A later caller may join the original cleanup again. Concurrent
      // callers share a single bounded wait and cannot report early success.
      _closeWait = null;
      throw TimeoutException('cloud capability close', serviceCloseTimeout);
    },
  );

  Future<void> _close() async {
    _syncTimer?.cancel();
    _hostingRetryTimer?.cancel();
    _hostingRetryTimer = null;
    final shares = _shares.values.toList();
    final folders = _folderShares.values.toList();
    final provisional = _provisionalEndpoints.values.toList();
    _provisionalEndpoints.clear();
    _shares.clear();
    _folderShares.clear();
    _hostLifetimes.clear();
    _bootDeadlines.clear();
    try {
      // Stop every host in this turn, even if a different endpoint is still
      // finishing a send. Owned endpoints and storage operations must settle.
      await Future.wait([
        for (final share in shares) share.close(),
        for (final folder in folders) folder.close(),
        for (final endpoint in provisional) endpoint.close(),
        ..._retiringEndpoints.values,
        if (_syncSubscription case final subscription?) subscription.cancel(),
        _metadataTasks.close().then<void>(
          (_) {},
          onError: (Object _, StackTrace _) {},
        ),
      ]);
    } finally {
      await _sync?.close();
    }
  }

  ContentManifest? _decodeManifest(Uint8List bytes) {
    try {
      final value = jsonDecode(utf8.decode(bytes));
      return value is Map
          ? ContentManifest.fromJson(Map<String, dynamic>.from(value))
          : null;
    } catch (_) {
      return null;
    }
  }

  Uint8List _randomBytes(int count) => Uint8List.fromList([
    for (var i = 0; i < count; i++) _random.nextInt(256),
  ]);

  int _allocateProviderEndpoint() {
    final used = {
      for (final capability in _capabilities.values) capability.endpointId,
      for (final capability in _folderCaps.values) capability.endpointId,
      ..._retiringEndpoints.keys,
      ..._failedRetiringEndpoints,
      if (_pendingFileCreate case final pending?) pending.capability.endpointId,
      if (_pendingFolderCreate case final pending?)
        pending.capability.endpointId,
      ..._creatingEndpoints,
      ..._lateCreatingEndpoints,
    };
    for (var offset = 0; offset < maxActiveShares; offset++) {
      final candidate = _providerEndpointBase + offset;
      if (!used.contains(candidate)) return candidate;
    }
    throw StateError('public share endpoint slots exhausted');
  }

  Future<CloudCapabilityEndpointPort> _hostNew({
    required Uint8List identitySeed,
    required String alias,
    required int endpointId,
    required int providerSlot,
  }) async {
    // The native operation can outlive the UI deadline, so give it its own
    // seed and reserve its endpoint slot until a late registration is closed.
    final seed = Uint8List.fromList(identitySeed);
    var expired = false;
    final launch =
        Future<CloudCapabilityEndpointPort>.sync(
              () => _network.host(
                identitySeed: seed,
                alias: alias,
                endpointId: endpointId,
                providerSlot: providerSlot,
              ),
            )
            .then((endpoint) async {
              if (expired || _closed || !seed.every((byte) => byte == 0)) {
                await endpoint.close();
                throw StateError(
                  'public share host retired or seed was not scrubbed',
                );
              }
              return endpoint;
            })
            .whenComplete(() => seed.fillRange(0, seed.length, 0));
    return launch.timeout(
      const Duration(seconds: 30),
      onTimeout: () {
        expired = true;
        _lateCreatingEndpoints.add(endpointId);
        unawaited(
          launch
              .then<void>((_) {}, onError: (Object _, StackTrace _) {})
              .whenComplete(() => _lateCreatingEndpoints.remove(endpointId)),
        );
        throw TimeoutException('public share host did not respond');
      },
    );
  }

  static bool _validProviderEndpoint(int endpointId) =>
      endpointId >= _providerEndpointBase &&
      endpointId < _providerEndpointBase + maxActiveShares;

  Future<void> _retireEndpoint(int endpointId, Future<void> Function() close) {
    // Keep the slot reserved until active work and descriptor withdrawal
    // settle, without delaying a local revoke on the network.
    final closing = Future<void>.sync(close);
    final pending = Future.wait<void>([
      ?_retiringEndpoints[endpointId],
      closing.then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) {
          // A failed withdrawal does not establish that the native endpoint
          // is gone. Keep its slot reserved for this service lifetime.
          _failedRetiringEndpoints.add(endpointId);
          _recordCloudFailure('cloud-share-endpoint-retire', error, stack);
        },
      ),
    ]);
    late final Future<void> withdrawal;
    withdrawal = pending.then<void>((_) {
      if (identical(_retiringEndpoints[endpointId], withdrawal)) {
        _retiringEndpoints.remove(endpointId);
      }
    });
    _retiringEndpoints[endpointId] = withdrawal;
    return closing;
  }
}

class _RegistryRow {
  const _RegistryRow({
    required this.itemId,
    required this.contentId,
    required this.seed,
    required this.alias,
    required this.link,
  });
  final String itemId;
  final String contentId;
  final String seed;
  final String alias;
  final String link;

  Map<String, dynamic> toJson() => {
    'item': itemId,
    'cid': contentId,
    'seed': seed,
    'alias': alias,
    'link': link,
  };

  static _RegistryRow? parse(Object? value) {
    try {
      if (value is! Map ||
          value.keys.any(
            (key) =>
                !const {'item', 'cid', 'seed', 'alias', 'link'}.contains(key),
          )) {
        return null;
      }
      final row = _RegistryRow(
        itemId: value['item'] as String,
        contentId: value['cid'] as String,
        seed: value['seed'] as String,
        alias: value['alias'] as String,
        link: value['link'] as String,
      );
      final seed = _decode32(row.seed);
      seed.fillRange(0, seed.length, 0);
      if (row.itemId.length > 128 ||
          row.contentId.length != 64 ||
          row.alias.length > 128 ||
          row.link.length > 2 * 1024 * 1024) {
        return null;
      }
      return row;
    } catch (_) {
      return null;
    }
  }
}

class _FolderRegistryRow {
  const _FolderRegistryRow({
    required this.folderId,
    required this.folderName,
    required this.seed,
    required this.alias,
    required this.link,
    required this.listingRevision,
    required this.listingJson,
  });
  final String folderId;
  final String folderName;
  final String seed;
  final String alias;
  final String link;
  final int listingRevision;
  final Map<String, dynamic> listingJson;

  _FolderRegistryRow copyWith({
    String? folderName,
    int? listingRevision,
    Map<String, dynamic>? listingJson,
  }) => _FolderRegistryRow(
    folderId: folderId,
    folderName: folderName ?? this.folderName,
    seed: seed,
    alias: alias,
    link: link,
    listingRevision: listingRevision ?? this.listingRevision,
    listingJson: listingJson ?? this.listingJson,
  );

  Map<String, dynamic> toJson() => {
    'folder': folderId,
    'name': folderName,
    'seed': seed,
    'alias': alias,
    'link': link,
    'lrev': listingRevision,
    'listing': listingJson,
  };

  static _FolderRegistryRow? parse(Object? value) {
    try {
      if (value is! Map ||
          value.keys.any(
            (key) => !const {
              'folder',
              'name',
              'seed',
              'alias',
              'link',
              'lrev',
              'listing',
            }.contains(key),
          )) {
        return null;
      }
      final listing = value['listing'];
      if (value['folder'] is! String ||
          value['name'] is! String ||
          value['seed'] is! String ||
          value['alias'] is! String ||
          value['link'] is! String ||
          value['lrev'] is! int ||
          (value['lrev'] as int) < 1 ||
          listing is! Map) {
        return null;
      }
      final row = _FolderRegistryRow(
        folderId: value['folder'] as String,
        folderName: value['name'] as String,
        seed: value['seed'] as String,
        alias: value['alias'] as String,
        link: value['link'] as String,
        listingRevision: value['lrev'] as int,
        listingJson: Map<String, dynamic>.from(listing),
      );
      final seed = _decode32(row.seed);
      seed.fillRange(0, seed.length, 0);
      if (row.folderId.length > 128 ||
          row.folderName.length > 512 ||
          row.alias.length > 128 ||
          row.link.length > 2 * 1024 * 1024) {
        return null;
      }
      return row;
    } catch (_) {
      return null;
    }
  }
}

Future<void> _closeHostedEndpoint(
  CloudCapabilityEndpointPort endpoint,
  StreamSubscription<Uint8List>? subscription,
  Future<void> draining,
) async {
  try {
    await subscription?.cancel();
  } finally {
    try {
      await draining;
    } finally {
      await endpoint.close();
    }
  }
}

class _HostedFolderShare {
  _HostedFolderShare(
    this.row,
    this.capability,
    this.endpoint,
    this.host,
    this.providerSlot,
  ) : attemptedRevision = row.listingRevision;
  _FolderRegistryRow row;
  int attemptedRevision;
  final CloudFolderCapability capability;
  final CloudCapabilityEndpointPort endpoint;
  final CloudFolderShareHost host;
  final int providerSlot;
  StreamSubscription<Uint8List>? subscription;
  Future<void>? _closing;

  bool streamReady = false;

  Future<void> close() {
    if (_closing case final closing?) return closing;
    streamReady = false;
    final current = subscription;
    subscription = null;
    return _closing = _closeHostedEndpoint(
      endpoint,
      current,
      host.stopServing(),
    );
  }
}

class _HostedShare {
  _HostedShare(
    this.row,
    this.capability,
    this.endpoint,
    this.providerSlot,
    this.lifetime,
  );
  final LocalExpiryBound lifetime;
  final _RegistryRow row;
  final CloudCapability capability;
  final CloudCapabilityEndpointPort endpoint;
  final int providerSlot;
  StreamSubscription<Uint8List>? subscription;
  bool streamReady = false;
  Future<void>? _closing;

  /// Per share, not per service: a holder who floods can only crowd out the
  /// share it was trusted with. One gate for the whole device would let that
  /// holder starve every OTHER share the user is hosting.
  final ServeAdmission admission = ServeAdmission();

  Future<void> close() {
    if (_closing case final closing?) return closing;
    streamReady = false;
    final current = subscription;
    subscription = null;
    return _closing = _closeHostedEndpoint(
      endpoint,
      current,
      admission.close(),
    );
  }
}

class _PieceRequest {
  const _PieceRequest({
    required this.shareId,
    required this.returnServicePublicKey,
    required this.returnAppId,
    required this.returnEndpointId,
    required this.pieceIndex,
    required this.chunkIndex,
    required this.nonce,
    required this.mac,
  });
  static const _length = 4 + 32 + 32 + 32 + 2 + 4 + 4 + 16 + 32;
  final Uint8List shareId;
  final Uint8List returnServicePublicKey;
  final Uint8List returnAppId;
  final int returnEndpointId;
  final int pieceIndex;
  final int chunkIndex;
  final Uint8List nonce;
  final Uint8List mac;

  factory _PieceRequest.create({
    required CloudCapability capability,
    required Uint8List returnServicePublicKey,
    required Uint8List returnAppId,
    required int returnEndpointId,
    required int pieceIndex,
    required int chunkIndex,
    required Uint8List nonce,
  }) => _PieceRequest(
    shareId: capability.shareId,
    returnServicePublicKey: returnServicePublicKey,
    returnAppId: returnAppId,
    returnEndpointId: returnEndpointId,
    pieceIndex: pieceIndex,
    chunkIndex: chunkIndex,
    nonce: nonce,
    mac: CloudCapabilityCodec.requestMac(
      capability: capability,
      returnServicePublicKey: returnServicePublicKey,
      returnAppId: returnAppId,
      returnEndpointId: returnEndpointId,
      pieceIndex: pieceIndex,
      chunkIndex: chunkIndex,
      requestNonce: nonce,
    ),
  );

  Uint8List encode() {
    final wire = Uint8List(_length)..setAll(0, utf8.encode('XCR1'));
    wire.setAll(4, shareId);
    wire.setAll(36, returnServicePublicKey);
    wire.setAll(68, returnAppId);
    final data = ByteData.sublistView(wire);
    data.setUint16(100, returnEndpointId, Endian.big);
    data.setUint32(102, pieceIndex, Endian.big);
    data.setUint32(106, chunkIndex, Endian.big);
    wire.setAll(110, nonce);
    wire.setAll(126, mac);
    return wire;
  }

  static _PieceRequest? parse(Uint8List wire) {
    if (wire.length != _length ||
        utf8.decode(wire.sublist(0, 4), allowMalformed: true) != 'XCR1') {
      return null;
    }
    final data = ByteData.sublistView(wire);
    return _PieceRequest(
      shareId: Uint8List.fromList(wire.sublist(4, 36)),
      returnServicePublicKey: Uint8List.fromList(wire.sublist(36, 68)),
      returnAppId: Uint8List.fromList(wire.sublist(68, 100)),
      returnEndpointId: data.getUint16(100, Endian.big),
      pieceIndex: data.getUint32(102, Endian.big),
      chunkIndex: data.getUint32(106, Endian.big),
      nonce: Uint8List.fromList(wire.sublist(110, 126)),
      mac: Uint8List.fromList(wire.sublist(126, 158)),
    );
  }
}

class _PieceResponse {
  const _PieceResponse({
    required this.shareId,
    required this.pieceIndex,
    required this.chunkIndex,
    required this.nonce,
    required this.sealed,
  });
  final Uint8List shareId;
  final int pieceIndex;
  final int chunkIndex;
  final Uint8List nonce;
  final Uint8List sealed;

  static _PieceResponse? parse(Uint8List wire) {
    const headerLength = 62;
    if (wire.length < headerLength ||
        utf8.decode(wire.sublist(0, 4), allowMalformed: true) != 'XCP1') {
      return null;
    }
    final data = ByteData.sublistView(wire);
    final sealedLength = data.getUint16(60, Endian.big);
    if (sealedLength < 16 || headerLength + sealedLength != wire.length) {
      return null;
    }
    return _PieceResponse(
      shareId: Uint8List.fromList(wire.sublist(4, 36)),
      pieceIndex: data.getUint32(36, Endian.big),
      chunkIndex: data.getUint32(40, Endian.big),
      nonce: Uint8List.fromList(wire.sublist(44, 60)),
      sealed: Uint8List.fromList(wire.sublist(headerLength)),
    );
  }

  Uint8List encode() {
    if (sealed.length > 0xffff) throw StateError('sealed chunk too large');
    final header = Uint8List(4 + 32 + 4 + 4 + 16 + 2);
    header.setAll(0, utf8.encode('XCP1'));
    header.setAll(4, shareId);
    final data = ByteData.sublistView(header);
    data.setUint32(36, pieceIndex, Endian.big);
    data.setUint32(40, chunkIndex, Endian.big);
    header.setAll(44, nonce);
    data.setUint16(60, sealed.length, Endian.big);
    return (BytesBuilder(copy: false)
          ..add(header)
          ..add(sealed))
        .toBytes();
  }
}

String _base64(Uint8List bytes) => base64Url.encode(bytes).replaceAll('=', '');
String _shareKey(Uint8List bytes) => _base64(bytes);

Uint8List _decode32(String value) {
  final decoded = Uint8List.fromList(
    base64Url.decode(base64Url.normalize(value)),
  );
  if (decoded.length != 32) throw const FormatException('expected 32 bytes');
  return decoded;
}

bool _equal(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  var diff = 0;
  for (var i = 0; i < left.length; i++) {
    diff |= left[i] ^ right[i];
  }
  return diff == 0;
}

final cloudCapabilityServiceProvider = Provider<CloudCapabilityService?>((ref) {
  if (ref.watch(sessionWorkIdentityProvider) == null) return null;
  final transport = ref.watch(veilTransportProvider);
  if (transport is! VeilFlutterTransport) return null;
  final group = ref.watch(groupServiceProvider);
  // The group provider is null while its signer is loading after unlock.
  // Do not build a temporary unbound host, read its registry, and immediately
  // retire it when the authenticated group service appears. A group service
  // with no linked devices is still enough for ordinary local bearer shares.
  if (group == null) return null;
  final service = CloudCapabilityService(
    ref.read(storageProvider),
    VeilCloudCapabilityNetwork(transport),
    sync: GroupCloudCapabilitySyncPort(group),
    bootClock: discoverBootSessionClock,
  );
  final close = ref
      .read(messagingServiceProvider)
      .registerShutdownTask(service.close);
  unawaited(
    service.start().then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {
        if (!service._closed) {
          errorJournal.record(
            kind: 'cloud-capability-start',
            error: error,
            stack: stack,
            atMs: DateTime.now().millisecondsSinceEpoch,
          );
        }
      },
    ),
  );
  ref.onDispose(() => unawaited(close()));
  return service;
});
