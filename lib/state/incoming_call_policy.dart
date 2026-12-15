import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/storage/storage.dart';
import 'app_controller.dart';
import 'providers.dart';

typedef IncomingCalls = ({bool direct, bool groups});

/// Only the unlocked roster contributes. Never put membership or call
/// preferences in the device-wide plaintext preference store.
final spaceCallDefaultsProvider = Provider<IncomingCallPolicy?>((ref) {
  final session = ref.watch(sessionProvider);
  if (session == null) return null;
  final stores = Set<Storage>.identity();
  for (final label in session.labels) {
    final storage = session.storageFor(label);
    if (storage != null) stores.add(storage);
  }
  if (stores.length < 2) return null;
  final policy = IncomingCallPolicy.forSpace(stores.toList());
  ref.onDispose(policy.dispose);
  return policy;
});

final incomingCallPolicyProvider = Provider<IncomingCallPolicy>((ref) {
  ref.watch(sessionWorkIdentityProvider);
  final policy = IncomingCallPolicy(
    ref.watch(storageProvider),
    defaults: ref.watch(spaceCallDefaultsProvider),
  );
  ref.onDispose(policy.dispose);
  return policy;
});

class IncomingCallPolicy extends ChangeNotifier {
  IncomingCallPolicy(Storage storage, {this.defaults})
    : _stores = [storage],
      _key = 'incoming_calls.v1' {
    defaults?.addListener(_refresh);
    ready = _load();
  }

  IncomingCallPolicy.forSpace(this._stores)
    : defaults = null,
      _key = 'space_incoming_calls.v1' {
    ready = _load();
  }

  final IncomingCallPolicy? defaults;
  final List<Storage> _stores;
  final String _key;
  late Future<void> ready;
  IncomingCalls? _value;
  bool _inherits = false;
  bool get inherits => defaults != null && _inherits;
  IncomingCalls? get value => _disposed
      ? null
      : inherits
      ? defaults!.value
      : _value;
  bool _disposed = false;
  bool _busy = false;
  bool get busy => _busy || (inherits && defaults!.busy);
  bool failed = false;

  void _refresh() {
    if (!_disposed) notifyListeners();
  }

  static IncomingCalls _decode(String? raw) => switch (raw) {
    null || 'all' => (direct: true, groups: true),
    'direct' => (direct: true, groups: false),
    'groups' => (direct: false, groups: true),
    'none' => (direct: false, groups: false),
    _ => throw const FormatException(),
  };

  Future<void> _load() async {
    _busy = true;
    try {
      final values = await Future.wait(
        _stores.map((s) => s.getSetting(_key)),
      ).timeout(const Duration(seconds: 5));

      if (_disposed) return;
      final raw = values.first;
      final fallback = raw == null || raw == 'inherit';
      // A partial space write must never enable calls that another copy
      // denies. Editing the defaults again repairs the diverging replicas.
      if (_key == 'space_incoming_calls.v1') {
        final saved = values.nonNulls.map(_decode).toSet();
        _value = (
          direct: saved.every((v) => v.direct),
          groups: saved.every((v) => v.groups),
        );
        failed = saved.length > 1;
      } else {
        if (fallback) await defaults?.ready;
        final local = fallback && defaults == null
            ? await _stores.single
                  .getSetting('space_incoming_calls.v1')
                  .timeout(const Duration(seconds: 5))
            : null;
        _value = _decode(fallback ? local : raw);
        _inherits = fallback;
        failed = false;
      }
    } catch (_) {
      failed = true;
      _value = null;
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  void retry() {
    if (_disposed || busy || value != null) return;
    defaults?.retry();
    ready = _load();
    notifyListeners();
  }

  Future<void> update({bool? direct, bool? groups}) async {
    final old = value;
    if (old == null || busy) return;
    final next = (direct: direct ?? old.direct, groups: groups ?? old.groups);
    await _save(next);
  }

  Future<void> inherit() async {
    if (defaults?.value == null || value == null || busy || inherits) return;
    await _save(null);
  }

  Future<void> _save(IncomingCalls? next) async {
    _busy = true;
    notifyListeners();
    try {
      final raw = switch (next) {
        null => 'inherit',
        (direct: true, groups: true) => 'all',
        (direct: true, groups: false) => 'direct',
        (direct: false, groups: true) => 'groups',
        (direct: false, groups: false) => 'none',
      };
      await Future.wait(_stores.map((s) => s.putSetting(_key, raw)));
      if (_disposed) return;
      _inherits = next == null;
      _value = next;
      failed = false;
    } catch (_) {
      if (_stores.length > 1 && !_disposed) await _load();
      failed = true;
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    defaults?.removeListener(_refresh);
    super.dispose();
  }
}
