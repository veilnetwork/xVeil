import '../../core/boot_session_clock_native.dart';
import '../../domain/chat.dart';
import 'local_history_retention_clock.dart';

/// Machine-local notification duration evidence, reusing the same boot and
/// process clock sources as local history-age observations. Stored calendar
/// deadlines and the portable preference payload are not rewritten.
class LocalNotificationClock {
  LocalNotificationClock(this._clock);

  final LocalHistoryRetentionClock _clock;

  LocalContactMuteDeadline? capture(
    DateTime? until,
    NotificationMuteMode mode,
  ) {
    if (until == null ||
        mode == NotificationMuteMode.all ||
        until.isAtSameMomentAs(kMuteForever)) {
      return null;
    }
    final observation = _clock.observe();
    if (observation == null) return null;
    return _bind(until.millisecondsSinceEpoch, mode, observation);
  }

  LocalContactMuteDeadline? restore(
    Object? raw,
    DateTime? until,
    NotificationMuteMode mode,
  ) {
    if (raw is! Map ||
        until == null ||
        raw['until'] != until.millisecondsSinceEpoch ||
        raw['mode'] != mode.name ||
        mode == NotificationMuteMode.all ||
        until.isAtSameMomentAs(kMuteForever)) {
      return null;
    }
    final observation = BootElapsedStamp.parse(raw['clock']);
    if (observation == null) return null;
    return _bind(until.millisecondsSinceEpoch, mode, observation);
  }

  LocalContactMuteDeadline? _bind(
    int untilMs,
    NotificationMuteMode mode,
    BootElapsedStamp observation,
  ) {
    final initialMs = untilMs - observation.calendarStampMs;
    // Duration's microsecond representation must not overflow even for an
    // out-of-range calendar setting. Such legacy values keep their old rule.
    if (initialMs > 0x7fffffffffffffff ~/ 1000) return null;
    return LocalContactMuteDeadline(
      untilMs: untilMs,
      mode: mode,
      observation: observation,
      remaining: () {
        final age = _clock.sample().elapsedSince(observation);
        if (age == null) return null;
        if (initialMs <= 0) return Duration.zero;
        final remaining = Duration(milliseconds: initialMs) - age;
        return remaining.isNegative ? Duration.zero : remaining;
      },
    );
  }

  static Map<String, Object> encode(LocalContactMuteDeadline value) => {
    'until': value.untilMs,
    'mode': value.mode.name,
    'clock': value.observation.toJson(),
  };
}
