import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/storage/storage.dart';
import 'app_controller.dart';
import 'providers.dart';

typedef IncomingCalls = ({bool direct, bool groups});

/// The storage view, not a global preference, owns this identity's choices.
/// Keep one stable object while editing so an active call is never torn down.
final incomingCallPolicyProvider = Provider<IncomingCallPolicy>((ref) {
  ref.watch(sessionWorkIdentityProvider);
  final policy = IncomingCallPolicy(ref.watch(storageProvider));
  ref.onDispose(policy.dispose);
  return policy;
});

class IncomingCallPolicy extends ChangeNotifier {
  IncomingCallPolicy(this._storage) {
    ready = _load();
  }

  static const _key = 'incoming_calls.v1';
  final Storage _storage;
  late Future<void> ready;
  IncomingCalls? _value;
  IncomingCalls? get value => _disposed ? null : _value;
  bool _disposed = false;
  bool _busy = false;
  bool get busy => _busy;
  bool failed = false;

  Future<void> _load() async {
    _busy = true;
    try {
      final raw = await _storage
          .getSetting(_key)
          .timeout(const Duration(seconds: 5));
      if (_disposed) return;
      _value = switch (raw) {
        null || 'all' => (direct: true, groups: true),
        'direct' => (direct: true, groups: false),
        'groups' => (direct: false, groups: true),
        'none' => (direct: false, groups: false),
        _ => throw const FormatException(),
      };
      failed = false;
    } catch (_) {
      // An unreadable policy must not silently enable ringing.
      failed = true;
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  void retry() {
    if (_disposed || _busy || _value != null) return;
    ready = _load();
    notifyListeners();
  }

  Future<void> update({bool? direct, bool? groups}) async {
    final old = value;
    if (old == null || _busy) return;
    final next = (direct: direct ?? old.direct, groups: groups ?? old.groups);
    _busy = true;
    notifyListeners();
    try {
      await _storage.putSetting(_key, switch (next) {
        (direct: true, groups: true) => 'all',
        (direct: true, groups: false) => 'direct',
        (direct: false, groups: true) => 'groups',
        (direct: false, groups: false) => 'none',
      });
      if (!_disposed) _value = next;
      failed = false;
    } catch (_) {
      failed = true;
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
