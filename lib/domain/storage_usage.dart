/// Logical file lengths for ONE enumerable identity, not allocated disk
/// blocks or an estimate of space freed by deletion (sparse/COW files differ).
/// Contains no paths, identity IDs or secrets. The shared catalog is excluded.
final class StorageUsage {
  const StorageUsage({
    required this.dataBytes,
    required this.blobBytes,
    required this.metadataBytes,
    required this.otherBytes,
    required this.files,
    required this.unrecognizedEntries,
  });

  final int dataBytes;
  final int blobBytes;
  final int metadataBytes;
  final int otherBytes;
  final int files;

  /// Unexpected files/directories are counted, never silently adopted as
  /// disposable application data. Even an empty unknown directory counts.
  final int unrecognizedEntries;
  int get totalBytes => dataBytes + blobBytes + metadataBytes + otherBytes;
}

abstract interface class StorageUsageSource {
  /// Null means unsupported; errors mean no complete measurement was obtained.
  Future<StorageUsage?> storageUsage();
}

/// Cooperative cancellation for advisory accounting only. Never cancels a
/// write or releases a native owner. Listeners unregister on completion.
final class StorageUsageCancellation {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  final _listeners = <void Function()>{};

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final listeners = _listeners.toList();
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }

  void Function() listen(void Function() listener) {
    if (_cancelled) {
      listener();
      return () {};
    }
    _listeners.add(listener);
    return () => _listeners.remove(listener);
  }
}

abstract interface class CancellableStorageUsageSource
    implements StorageUsageSource {
  /// Returns null when cancelled, after all admitted inspection has unwound.
  /// A cancelled walk must never publish its partial result.
  Future<StorageUsage?> storageUsageCancellable(
    StorageUsageCancellation cancellation,
  );
}
