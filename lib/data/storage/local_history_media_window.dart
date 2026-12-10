import 'dart:convert';

import '../../core/boot_session_clock_native.dart';
import '../../domain/device_history_ask.dart';
import 'local_history_retention_clock.dart';

/// The user's local, one-time choice to fetch large history attachments.
/// It does not grant access to any content or change the peer authorization
/// path. Legacy settings contain a calendar deadline; newly written settings
/// use only local elapsed evidence to decide whether the choice still holds.
class LocalHistoryMediaWindow {
  LocalHistoryMediaWindow(this._clock);

  final LocalHistoryRetentionClock _clock;

  String encodeChoice(bool enabled) {
    if (!enabled) return '';
    final observed = _clock.observe();
    if (observed == null) return '';
    return jsonEncode({'v': 2, 'clock': observed.toJson()});
  }

  bool active(String? raw) {
    if (raw == null || raw.isEmpty) return false;
    final sample = _clock.sample();
    final legacy = int.tryParse(raw);
    if (legacy != null) {
      final now = sample.wall.millisecondsSinceEpoch;
      // A v1 deadline is not proof of continuity. In particular an old
      // selection cannot justify a new interval longer than the original.
      return legacy > now &&
          legacy <= now + kHeavyHistoryMediaWindow.inMilliseconds;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['v'] != 2) return false;
      final observed = BootElapsedStamp.parse(decoded['clock']);
      if (observed == null) return false;
      final age = sample.elapsedSince(observed);
      // If elapsed continuity has been lost (e.g. a different boot), use
      // the regular auto-download policy. Never invent another 24 hours.
      return age != null && age < kHeavyHistoryMediaWindow;
    } catch (_) {
      return false;
    }
  }
}
