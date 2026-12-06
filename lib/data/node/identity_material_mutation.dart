import '../storage/hidden_volume_storage.dart';
import '../storage/storage.dart';

final _identityMutations = Expando<Future<void>>();

/// Serialize read/validate/publish operations on one unlocked storage facade.
/// A rejected or failed operation cannot poison the next queued one. Real
/// storage owns accepted work until it settles, including time in the queue:
/// closing the space cannot redirect an old write into a new identity.
Future<T> runIdentityMaterialMutation<T>(
  Storage storage,
  Future<T> Function() mutate,
) {
  Future<T> enqueue() {
    final previous = _identityMutations[storage] ?? Future<void>.value();
    final work = previous.then((_) => mutate());
    _identityMutations[storage] = work.then<void>((_) {}, onError: (_, _) {});
    return work;
  }

  return storage is HiddenVolumeStorage
      ? storage.runSovereignMutation(enqueue)
      : enqueue();
}
