import 'dart:convert';
import 'dart:io';

import '../../core/boot_session_clock.dart';
import 'app_update.dart';

/// Update preferences shared by all profiles of this installation.
///
/// Everything else this app remembers is per profile, and rightly so: profiles
/// are meant to be independent. These two are different, because what they
/// govern is a packet leaving the machine.
///
/// `SharedPreferences` looked install-wide and is not: production swaps the
/// platform backend for a file inside the active profile's directory. So a
/// person who turned update checks off in one profile got a request to
/// github.com from the next one, and the daily throttle restarted per profile
/// — one beacon per profile per day, each one timed to that profile being
/// opened (report15 X15-M17). I had earlier reported that this did not hold,
/// on the strength of the provider not being overridden anywhere; the backend
/// swap is what I had not looked at.
///
/// Shared across profiles ON PURPOSE, and it makes them less distinguishable
/// rather than more: the stamp says a check happened, never which profile made
/// it, so a check from a hidden profile is indistinguishable from one made by
/// the profile anybody can see. The alternative — a stamp per profile — is
/// what let each of them announce itself.
///
/// Optional peer discovery and automatic downloading are separate choices.
class InstallUpdatePrefs {
  InstallUpdatePrefs(this.path, {this._bootClock, this._elapsed});

  /// Beside the profile directories, never inside one.
  static String pathIn(String supportDir) => '$supportDir/xveil.install.json';

  final String path;
  final BootSessionClock? _bootClock;
  final Duration Function()? _elapsed;

  /// True when the file is THERE and could not be understood.
  ///
  /// Kept apart from "not there", because the two mean opposite things for the
  /// one setting that stops a packet. A missing file is a fresh install and
  /// the defaults apply; a corrupt one may be somebody's opt-out that this
  /// process cannot read, and reading it as "no opt-out" is how a choice is
  /// lost by accident (report16 XV-14).
  bool _unreadable = false;

  Map<String, Object?> _read() {
    final file = File(path);
    try {
      if (!file.existsSync()) {
        _unreadable = false;
        return {};
      }
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is Map<String, Object?>) {
        _unreadable = false;
        return decoded;
      }
    } catch (_) {
      // Fall through: there is a file and it did not parse.
    }
    _unreadable = true;
    return {};
  }

  /// Did the write reach the disk?
  ///
  /// Answered rather than swallowed. A read-only directory or a full disk
  /// leaves this file exactly as it was, and the two things it holds both stop
  /// meaning what the caller thinks: an opt-out that is not on disk is back to
  /// "on" at the next launch, and a check stamp that is not on disk makes
  /// every launch ask github.com again (report17 XV17-M2).
  bool _write(Map<String, Object?> values) {
    try {
      final file = File(path);
      file.parent.createSync(recursive: true);
      // Written beside and renamed over. `writeAsStringSync` truncates first,
      // so a crash or a full disk in the middle leaves a half-written file —
      // which the reader cannot parse, and which is exactly the state that
      // must not be read as "nobody opted out".
      final temp = File('$path.tmp');
      temp.writeAsStringSync(jsonEncode(values), flush: true);
      temp.renameSync(path);
      _unreadable = false;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// The stamp this SESSION has set, whether or not it reached the disk.
  ///
  /// A stamp that could not be written used to be forgotten entirely, so a
  /// device with a read-only support directory asked github.com on every
  /// launch — and, within one long-running session, on every check. Held here
  /// so the interval still holds for as long as this process lives; the disk
  /// is what makes it hold across launches, and that part cannot be faked.
  DateTime? _sessionLastCheck;
  Duration? _sessionAttemptAt;

  /// Age of the most recent check, when witnessed without a calendar.
  /// Only the same boot's marker can interpret persisted uptime. A failed
  /// read or a different boot falls back to the existing calendar policy.
  Duration? get elapsedCheckAge {
    final attempted = _sessionAttemptAt;
    final elapsed = _elapsed?.call();
    if (attempted != null && elapsed != null && elapsed >= attempted) {
      return elapsed - attempted;
    }
    final boot = _bootClock;
    if (boot == null) return null;
    final values = _read();
    final witness = values['lastCheckElapsed'];
    if (witness is! Map) return null;
    final micros = witness['uptimeUs'];
    if (values['lastCheckMs'] is! int ||
        witness['wallMs'] != values['lastCheckMs'] ||
        witness['boot'] != boot.marker ||
        micros is! int ||
        micros < 0) {
      return null;
    }
    final uptime = boot.read();
    if (uptime == null || uptime.inMicroseconds < micros) return null;
    return uptime - Duration(microseconds: micros);
  }

  bool checkDue(DateTime now) {
    final age = elapsedCheckAge;
    if (age != null) return age >= kUpdateCheckInterval;
    return shouldCheckForUpdate(lastCheck: lastCheck, now: now);
  }

  /// Record a check (automatic checks record before starting the request).
  /// The wall date is for display and old builds; local timing evidence
  /// never leaves this file.
  void recordCheck(DateTime at) {
    _sessionLastCheck = at;
    _sessionAttemptAt = _elapsed?.call();
    final values = _read();
    values['lastCheckMs'] = at.millisecondsSinceEpoch;
    final uptime = _bootClock?.read();
    if (uptime != null) {
      values['lastCheckElapsed'] = {
        'wallMs': at.millisecondsSinceEpoch,
        'boot': _bootClock!.marker,
        'uptimeUs': uptime.inMicroseconds,
      };
    } else {
      values.remove('lastCheckElapsed');
    }
    _write(values);
  }

  bool get discoverUpdateMirrors => _read()['desktopDht'] == true;
  bool get desktopAutomatic {
    final values = _read();
    if (_unreadable) return false;
    final setting = values['desktopAutomatic'] ?? values['enabled'];
    return setting == null || setting == true;
  }

  bool configureDesktop({required bool dht, required bool automatic}) {
    final values = _read();
    if (_unreadable) return false;
    values['desktopDht'] = dht;
    values['desktopAutomatic'] = automatic;
    return _write(values);
  }

  /// Whether to look for a newer release at all. Null when nobody has said.
  bool? get enabled {
    final values = _read();
    // A file that is there and unreadable answers NO, not "nobody said".
    // Whatever it held, the direction that sends no packet is the one to take
    // when the answer cannot be read.
    if (_unreadable) return false;
    final value = values['enabled'];
    return value is bool ? value : null;
  }

  set enabled(bool? value) {
    setEnabled(value);
  }

  /// [enabled], reporting whether the choice reached the disk.
  ///
  /// The setter above stays for callers that cannot act on the answer; this is
  /// for the one that can. A choice that did not persist is honoured for this
  /// session and gone at the next launch, and the person is entitled to know
  /// which of the two they got.
  bool setEnabled(bool? value) {
    final values = _read();
    if (value == null) {
      values.remove('enabled');
    } else {
      values['enabled'] = value;
    }
    return _write(values);
  }

  /// When the last check happened, so the next is a day later and not a launch
  /// later. Null when none has.
  DateTime? get lastCheck {
    final value = _read()['lastCheckMs'];
    final stored = value is int
        ? DateTime.fromMillisecondsSinceEpoch(value)
        : null;
    final session = _sessionLastCheck;
    if (_sessionAttemptAt != null && session != null) return session;
    if (stored == null) return session;
    if (session == null) return stored;
    // The later of the two: a stamp this session set but could not write is
    // still the last time this device asked.
    return session.isAfter(stored) ? session : stored;
  }

  set lastCheck(DateTime? value) {
    _sessionLastCheck = value;
    _sessionAttemptAt = null;
    final values = _read();
    values.remove('lastCheckElapsed');
    if (value == null) {
      values.remove('lastCheckMs');
    } else {
      values['lastCheckMs'] = value.millisecondsSinceEpoch;
    }
    _write(values);
  }
}
