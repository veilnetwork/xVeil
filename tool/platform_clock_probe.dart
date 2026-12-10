// Local-only stand probe for the same Dart FFI clocks used by xVeil.
// Compiles as a standalone executable; no app profile, network, or OS clock
// changes. "record" and "verify" use an explicitly supplied scratch file and
// exercise a process restart. Never print the boot marker or the stamp.
import 'dart:convert';
import 'dart:io';

import 'package:xveil/core/boot_session_clock_native.dart';
import 'package:xveil/core/continuous_elapsed_clock.dart';

const _offsetSeconds = [
  0,
  -120,
  120,
  -3600,
  3600,
  -86400,
  86400,
  -365 * 86400,
  365 * 86400,
  -3650 * 86400,
  3650 * 86400,
];

void _require(bool condition, String description) {
  if (!condition) throw StateError(description);
}

Future<void> main(List<String> args) async {
  if (args.length != 2 || !['record', 'verify'].contains(args.first)) {
    stderr.writeln('Usage: platform-clock-probe record|verify <scratch-file>');
    exitCode = 2;
    return;
  }

  final start = readContinuousUptime();
  _require(start != null, 'native continuous uptime unavailable');
  final elapsed = startContinuousElapsedClock();
  await Future<void>.delayed(const Duration(milliseconds: 50));
  final end = readContinuousUptime();
  _require(end != null && end > start!, 'continuous uptime did not advance');
  _require(elapsed() > Duration.zero, 'relative elapsed clock did not advance');
  stdout.writeln('continuous uptime: PASS');

  final boot = await discoverNativeBootSessionClock();
  if (boot == null && Platform.isAndroid) {
    // The standalone shell executable cannot invoke the GUI BOOT_COUNT
    // fallback. Keep this limitation explicit instead of claiming success.
    stdout.writeln('boot witness: unavailable to shell probe');
    exitCode = 3;
    return;
  }
  _require(boot != null, 'native boot witness unavailable');
  final clock = boot!;
  final file = File(args.last);
  if (args.first == 'record') {
    final stamp = DateTime.utc(2026, 12, 9).millisecondsSinceEpoch;
    final rows = <Map<String, Object>>[];
    for (final seconds in _offsetSeconds) {
      final calendar = stamp + seconds * 1000;
      final observed = BootElapsedStamp.observe(clock, calendar);
      _require(observed != null, 'could not observe elapsed stamp');
      rows.add(observed!.toJson());
    }
    _require(!await file.exists(), 'scratch file already exists');
    await file.writeAsString(jsonEncode(rows), flush: true);
    stdout.writeln('recorded ${rows.length} local calendar cases: PASS');
    return;
  }

  final raw = jsonDecode(await file.readAsString());
  _require(
    raw is List && raw.length == _offsetSeconds.length,
    'bad scratch data',
  );
  for (final item in raw as List) {
    final stamp = BootElapsedStamp.parse(item);
    _require(stamp != null, 'invalid recorded elapsed stamp');
    final witness = stamp!;
    final age = witness.age(clock, witness.calendarStampMs);
    _require(
      age != null && age > Duration.zero && age < const Duration(hours: 1),
      'same-boot elapsed age not recovered',
    );
    _require(
      witness.age(clock, witness.calendarStampMs + 1) == null,
      'different operation stamp was accepted',
    );
  }
  stdout.writeln(
    'same-boot elapsed restart matrix: PASS (${raw.length} cases)',
  );
}
