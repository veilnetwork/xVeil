import 'dart:async';
import 'dart:convert';

import 'boot_session_clock_native.dart';
import 'continuous_elapsed_clock.dart';

typedef DelegationClockReading = ({DateTime wall, Duration elapsed});

/// Profile-local calendar observations, independent of which identity is
/// admitted (or whether one exists). Never a certificate or time authority.
class DelegationCalendarWitness {
  const DelegationCalendarWitness(this.marker, this.reading);

  final String marker;
  final DelegationClockReading reading;

  String encode() => jsonEncode({
    'boot': marker,
    'wallUs': reading.wall.microsecondsSinceEpoch,
    'elapsedUs': reading.elapsed.inMicroseconds,
  });

  static DelegationCalendarWitness? decode(String raw) {
    if (raw.length > 512) return null;
    try {
      final data = jsonDecode(raw);
      if (data is! Map ||
          data['boot'] is! String ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(data['boot'] as String) ||
          data['wallUs'] is! int ||
          data['elapsedUs'] is! int ||
          (data['elapsedUs'] as int) < 0) {
        return null;
      }
      final wallUs = data['wallUs'] as int;
      // Bound arithmetic even for a corrupt local preference.
      if (wallUs < -62135596800000000 ||
          wallUs > 253402300799999999 ||
          (data['elapsedUs'] as int) > 1000000000000000000) {
        return null;
      }
      return DelegationCalendarWitness(data['boot'] as String, (
        wall: DateTime.fromMicrosecondsSinceEpoch(wallUs, isUtc: true),
        elapsed: Duration(microseconds: data['elapsedUs'] as int),
      ));
    } catch (_) {
      return null;
    }
  }
}

/// Bound to the local profile preferences lifetime, never synchronized.
class DelegationCalendarWitnessStore {
  const DelegationCalendarWitnessStore({
    required this.read,
    required this.write,
  });
  final String? Function() read;
  final Future<bool> Function(String) write;
}

/// Local continuity evidence only. It cannot prove the initial OS clock
/// correct; it prevents a detected jump from silently producing a new signed
/// credential. Confirmation is bound to the reading actually shown to the user.
class DelegationCalendarGuard {
  DelegationCalendarGuard({
    DateTime Function()? wall,
    Duration Function()? elapsed,
    Future<DelegationCalendarWitnessStore>? store,
    Future<BootSessionClock?> Function()? bootClock,
    this.tolerance = const Duration(minutes: 1),
  }) : _wall = wall ?? DateTime.now,
       _elapsed = elapsed ?? startContinuousElapsedClock() {
    if (store != null && bootClock != null) {
      _anchor = read();
      _initializing = true;
      ready = _restore(store, bootClock);
    } else {
      ready = Future.value();
    }
  }

  final DateTime Function() _wall;
  final Duration Function() _elapsed;
  final Duration tolerance;
  DelegationClockReading? _anchor;
  BootSessionClock? _boot;
  DelegationClockReading? _bootAnchor;
  DelegationCalendarWitnessStore? _store;
  bool _initializing = false;
  bool _mustConfirm = false;
  late final Future<void> ready;
  Future<void> _writes = Future.value();

  DelegationClockReading read() => (wall: _wall(), elapsed: _elapsed());

  bool _matches(DelegationClockReading prior, DelegationClockReading next) {
    final elapsed = next.elapsed - prior.elapsed;
    if (elapsed.isNegative) return false;
    final drift = next.wall.difference(prior.wall) - elapsed;
    return drift.abs() <= tolerance;
  }

  DelegationClockReading? _bootReading(DateTime wall) {
    final uptime = _boot?.read();
    return uptime == null ? null : (wall: wall, elapsed: uptime);
  }

  Future<void> _restore(
    Future<DelegationCalendarWitnessStore> store,
    Future<BootSessionClock?> Function() bootClock,
  ) async {
    try {
      // Resolve the preferences owner even if the OS probe is unsupported.
      // No late callback may re-anchor after the bounded startup attempt.
      _store = await store.timeout(const Duration(seconds: 3));
      _boot = await bootClock().timeout(const Duration(seconds: 2));
      if (_boot == null) return;
      final raw = _store!.read();
      final saved = raw == null ? null : DelegationCalendarWitness.decode(raw);
      final current = _bootReading(_wall());
      if (raw != null && saved == null) {
        _mustConfirm = true;
      } else if (saved != null && saved.marker == _boot!.marker) {
        // Keep the original anchor, even if the new process started after a
        // calendar jump. Do not overwrite that evidence with the wrong clock.
        _bootAnchor = saved.reading;
        if (current == null || current.elapsed < saved.reading.elapsed) {
          _mustConfirm = true;
        }
      } else if (current != null && _matches(_anchor!, read())) {
        // New boot: no assertion about the correctness of absolute UTC.
        _bootAnchor = current;
        _persist(current);
      }
    } catch (_) {
      // Optional continuity evidence cannot become an absolute time source.
      // Preserve the process-local guard on unsupported or failed I/O.
    } finally {
      _initializing = false;
    }
  }

  void _persist(DelegationClockReading reading) {
    final store = _store, boot = _boot;
    if (store == null || boot == null) return;
    final encoded = DelegationCalendarWitness(boot.marker, reading).encode();
    // Order the initial anchor and subsequent explicit confirmations. A
    // failed write must not make an existing continuity check pass.
    _writes = _writes.then((_) async {
      try {
        await store.write(encoded);
      } catch (_) {
        // A retired profile or a failed preference write is non-authoritative.
      }
    });
  }

  bool get continuous {
    if (_initializing || _mustConfirm) return false;
    final next = read();
    final anchor = _anchor ??= next;
    if (!_matches(anchor, next)) return false;
    final priorBoot = _bootAnchor;
    if (priorBoot == null) return true;
    final currentBoot = _bootReading(next.wall);
    return currentBoot != null && _matches(priorBoot, currentBoot);
  }

  bool confirm(DelegationClockReading shown) {
    if (_initializing) return false;
    final next = read();
    if (!_matches(shown, next)) return false;
    _anchor = next;
    _mustConfirm = false;
    final boot = _bootAnchor = _bootReading(next.wall);
    if (boot != null) _persist(boot);
    return true;
  }
}
