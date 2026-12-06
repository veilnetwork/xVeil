import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/storage/storage.dart';
import '../data/node/managed_node.dart';
import 'providers.dart';

const _kManagedNodesKey = 'managed_nodes';

/// The user's registry of managed nodes ("Мои узлы"), persisted as a JSON list
/// under one setting key INSIDE the encrypted container (via
/// [Storage.putSetting]/[Storage.getSetting]). Loaded lazily once the container
/// is open; mutations write through immediately.
class ManagedNodesController extends AsyncNotifier<List<ManagedNode>> {
  /// The storage THIS build belongs to.
  ///
  /// Read at the moment of use before, and the notifier watched nothing — so
  /// after an all-online switch, which `AppController._activateOnline`
  /// performs with no teardown, the screen went on showing A's hosts, users
  /// and host-key fingerprints while a mutation wrote the whole registry into
  /// B's storage. A's server list is not something B is meant to know
  /// (report17 XV17-H3).
  late Storage _storage;
  int _buildGeneration = 0;

  @override
  Future<List<ManagedNode>> build() async {
    // WATCHED: a switch rebuilds this notifier against the identity now shown.
    final storage = _storage = ref.watch(storageProvider);
    _buildGeneration++;
    // The instance survives a rebuild, so this cache must not. It records what
    // was last written to the PREVIOUS identity's storage, and B's disk holds
    // something else entirely: left standing, it would suppress a real write
    // to B as "unchanged on disk".
    _lastPersisted = null;
    // Distinguish an absent registry from a failed or partial read. In the
    // latter case AsyncError drives the retry view, not an editable empty list.
    final raw = await storage.getSetting(_kManagedNodesKey);
    return ManagedNode.decodeListForUpdate(raw);
  }

  /// Commit [nodes], then show them. Null on success, the failure text
  /// otherwise.
  ///
  /// The order is the point. It used to set the state FIRST and swallow the
  /// write error, so the screen showed a node as saved that was never
  /// committed — the user found out at the next launch, when it was simply
  /// gone and nothing had ever said so (report9 X-05). Optimism is only
  /// honest where it can be taken back, and this could not: the caller had
  /// already been told it worked.
  ///
  /// A failure is REPORTED rather than thrown, because the fingerprint-pinning
  /// callers upsert from inside SSH flows that catch `SshException` and
  /// nothing else — making this throw would turn a settings write into an
  /// unhandled error in three places that have nothing to do with settings.
  bool _current(Storage storage, int generation) =>
      ref.mounted &&
      _buildGeneration == generation &&
      identical(_storage, storage) &&
      identical(ref.read(storageProvider), storage);

  Future<String?> _persist(
    List<ManagedNode> nodes,
    Storage storage,
    int generation,
  ) async {
    if (!_current(storage, generation)) {
      return 'Managed node registry changed before saving';
    }
    final json = ManagedNode.encodeList(nodes);
    if (json == _lastPersisted) {
      state = AsyncData(nodes); // unchanged on disk; still the current list
      return null; // skip a redundant commit
    }
    // The storage this build belongs to, not whichever is active by the time
    // a queued mutation reaches the front.
    try {
      await storage.putSetting(_kManagedNodesKey, json);
    } catch (e) {
      // Only OUR cache. See the guard below for why this is conditional.
      if (_current(storage, generation)) _lastPersisted = null;
      return '$e';
    }
    // The write above went where it belonged: to the storage this operation
    // was asked for. Everything below is about whoever is CURRENT.
    //
    // `_serialized` checks the storage when a queued mutation reaches the
    // front, which is one moment too early: an operation already inside
    // `putSetting` when the identity changes passes that check and comes back
    // here afterwards. This notifier is REUSED across builds — riverpod
    // re-runs `build()` on the same object — so `_lastPersisted` and `state`
    // now belong to B, and publishing A's list into them put A's hosts, users
    // and TOFU host-key fingerprints on B's screen and, at the next B
    // mutation, into B's container (report18 XV18-H4).
    if (!_current(storage, generation)) return null;
    _lastPersisted = json;
    state = AsyncData(nodes);
    return null;
  }

  /// The last JSON we actually persisted, so a no-op upsert (e.g. a status probe
  /// re-reporting an unchanged node) does not re-commit — each settings write is
  /// its own padded log commit, so redundant writes are pure container bloat.
  String? _lastPersisted;

  /// Mutations run one at a time.
  ///
  /// Each one reads the list, changes it and writes the whole thing back. Two
  /// of them started together both read the list BEFORE either write lands,
  /// and the second write puts back a list that never saw the first change —
  /// on a different node, even. What is lost is whatever the other one was
  /// doing, and one of the things these writes carry is a TOFU host-key pin
  /// (report16 XV-09).
  ///
  /// A queue rather than a lock: the operations are short, ordering between
  /// them does not matter, and every caller already awaits its own answer.
  Future<void> _tail = Future<void>.value();

  Future<String?> _serialized(
    List<ManagedNode>? Function(List<ManagedNode>) mutate,
  ) {
    final asked = _storage;
    final generation = _buildGeneration;
    final next = _tail.then((_) async {
      if (!_current(asked, generation)) return 'Managed node registry changed';
      // A command can reach the queue before the asynchronous first read.
      // Wait for that snapshot, never use Riverpod's previous/loading value
      // (which can belong to a different identity after a rebuild).
      try {
        if (state.isLoading) {
          await future.timeout(const Duration(seconds: 10));
        }
      } catch (_) {
        return 'Managed node registry could not be read; existing records preserved';
      }
      if (!_current(asked, generation)) return 'Managed node registry changed';
      final data = state.asData;
      if (state.isLoading || state.hasError || data == null) {
        return 'Managed node registry could not be read; existing records preserved';
      }
      final nodes = mutate(data.value);
      if (nodes == null) return null;
      return _persist(nodes, asked, generation);
    });
    _tail = next.then((_) {}, onError: (Object _) {});
    return next;
  }

  /// Add a new node, or replace the existing one with the same id. Null on
  /// success, the failure text otherwise — see [_persist] for why this is
  /// returned and not thrown.
  Future<String?> upsert(ManagedNode node) => _serialized((cur) {
    final idx = cur.indexWhere((n) => n.id == node.id);
    final next = [...cur];
    if (idx >= 0) {
      next[idx] = node;
    } else {
      next.add(node);
    }
    return next;
  });

  /// Change the node with [id] by applying [change] to the record as it stands
  /// NOW. Null on success, the failure text otherwise — and null when there is
  /// no such node any more, because a record somebody deleted is not a failure
  /// to write one. Interactive editors can opt into a missing-record error
  /// with [requireExisting], rather than resurrecting a deleted entry.
  ///
  /// This exists because [upsert] takes a whole record, and every caller had
  /// one it captured earlier. The SSH dialog pins a host key on first contact
  /// and saves it; the callback that runs straight afterwards then wrote back
  /// the object it had been handed BEFORE that, wiping the pin. The next
  /// connection was first-contact again, so a key that had been confirmed once
  /// could be replaced by somebody else's and confirmed again — over a
  /// connection that carries a root-capable credential and a command.
  ///
  /// The same shape lost `autoUpdate` and `veilVersion`: an editor that
  /// rebuilt a record from a form silently turned off a switch that had
  /// started a root timer on a server, and the screen then said it was off.
  ///
  /// Take the current record, change what you mean to change, leave the rest.
  Future<String?> updateById(
    String id,
    ManagedNode Function(ManagedNode current) change, {
    bool requireExisting = false,
  }) async {
    var found = false;
    final error = await _serialized((cur) {
      final idx = cur.indexWhere((n) => n.id == id);
      if (idx < 0) return null;
      found = true;
      final next = [...cur];
      next[idx] = change(cur[idx]);
      return next;
    });
    return error ??
        (requireExisting && !found ? 'Managed node no longer exists' : null);
  }

  /// Drop the node with [id]. Null on success, the failure text otherwise.
  Future<String?> remove(String id) =>
      _serialized((cur) => cur.where((n) => n.id != id).toList());
}

final managedNodesProvider =
    AsyncNotifierProvider<ManagedNodesController, List<ManagedNode>>(
      ManagedNodesController.new,
    );

/// Only a completed, successful read can establish that the registry is empty.
int? knownManagedNodeCount(AsyncValue<List<ManagedNode>> value) =>
    value.isLoading || value.hasError ? null : value.asData?.value.length;
