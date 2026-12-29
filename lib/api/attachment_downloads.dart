// What `GET /v1/files/download` is allowed to hand over.
//
// The route took a `fileId` and read it straight out of the store. The store
// is not an attachment store: the same namespace holds `groups.index` and
// `group:<hex>` — whose JSON carries epoch keys in `kk`/`ckk` — and
// `cloud.capabilities.registry.v2`, whose rows carry a provider's private
// seed. A read-only bearer token, which is meant to read messages, could ask
// for those by name and receive them (report24 A4-1).
//
// A denylist of today's internal names would be a promise about names nobody
// has written yet. This asks the opposite question — is this id something a
// MESSAGE or the cloud index actually references — so a blob that is not
// somebody's attachment is not downloadable no matter what it is called.
//
// ## The cost, and why it is bounded this way
//
// The provenance set comes from [Storage.sharedContentReferenceSnapshot],
// which walks the message log. Doing that per request would turn a download
// loop into a scan loop, so the answer is cached for [ttl]. A MISS refreshes
// at most once every [refreshFloor] — enough that an attachment which arrived
// a second ago becomes downloadable without a wait, while a caller asking for
// ids that do not exist cannot drive a scan per request.

import '../core/continuous_elapsed_clock.dart';
import '../data/storage/storage.dart';
import 'api_server.dart';
import 'blob_sources.dart';

/// Serves stored blobs, but only those a message or the cloud index references.
class AttachmentDownloads {
  AttachmentDownloads(
    this._storage, {
    Duration ttl = const Duration(seconds: 30),
    Duration refreshFloor = const Duration(seconds: 5),
    int Function()? elapsedMs,
    bool Function()? current,
  }) : _current = current ?? _always,
       _ttl = ttl.inMilliseconds,
       _floor = refreshFloor.inMilliseconds,
       _elapsedMs = elapsedMs ?? _startElapsedMs();

  static int Function() _startElapsedMs() {
    final elapsed = startContinuousElapsedClock();
    return () => elapsed().inMilliseconds;
  }

  final Storage _storage;
  final int _ttl;
  final int _floor;
  final int Function() _elapsedMs;

  static bool _always() => true;
  final bool Function() _current;
  Set<String> _referenced = const {};
  int? _refreshedAtTickMs;
  bool Function() _valid = _always;
  Future<void>? _refreshing;

  Future<bool> mayServe(String fileId) async {
    if (fileId.isEmpty || !_current()) return false;
    final refreshedAt = _refreshedAtTickMs;
    final age = refreshedAt == null ? null : _elapsedMs() - refreshedAt;
    if (_refreshing != null ||
        age == null ||
        age < 0 ||
        age > _ttl ||
        !_valid() ||
        (!_referenced.contains(fileId) && age > _floor)) {
      await (_refreshing ??= _refresh().whenComplete(() => _refreshing = null));
    }
    return _current() && _valid() && _referenced.contains(fileId);
  }

  /// Pin the original session across the size read and each range read.
  Future<ApiBlobSource?> open(
    String fileId, {
    String contentType = 'application/octet-stream',
  }) async {
    if (!await mayServe(fileId)) return null;
    final store = _storage;
    if (!_current() || !_valid()) return null;
    final session = store is AttachmentReadFence
        ? (store as AttachmentReadFence).captureAttachmentSession()
        : _always;
    bool sameSession() => _current() && session();
    // An unrelated deletion should not abort a large transfer. Recheck
    // references after a change, but never move a stream to another store.
    bool allowed() => sameSession() && _valid() && _referenced.contains(fileId);

    final source = await storedBlobSource(
      _storage,
      fileId,
      contentType: contentType,
    );
    if (source == null || !allowed()) return null;
    return ApiBlobSource(
      size: source.size,
      contentType: source.contentType,
      read: (offset, length) async {
        if (!sameSession()) return null;
        if (!_valid() || _refreshing != null) await mayServe(fileId);
        if (!allowed()) return null;
        final chunk = await source.read(offset, length);
        if (!sameSession()) return null;
        if (!_valid() || _refreshing != null) await mayServe(fileId);
        return allowed() ? chunk : null;
      },
    );
  }

  Future<void> _refresh() async {
    // Publish atomically so a normal refresh does not interrupt an active
    // stream. A failed walk installs only a bounded negative cache.
    Set<String> next = const {};
    bool Function() fence = _always;
    try {
      final store = _storage;
      final valid = store is AttachmentReadFence
          ? (store as AttachmentReadFence).captureAttachmentReadFence()
          : _always;
      if (!valid()) return;
      final snapshot = await store.sharedContentReferenceSnapshot();
      if (!snapshot.complete || !_current() || !valid()) return;
      next = Set.unmodifiable(
        snapshot.downloadableContentIds ?? snapshot.referencedContentIds,
      );
      fence = valid;
    } catch (_) {
      // The store may have closed while its inventory was being read.
    } finally {
      _referenced = next;
      _valid = fence;
      _refreshedAtTickMs = _elapsedMs();
    }
  }
}
