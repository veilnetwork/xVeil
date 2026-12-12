// Isolated Android clock probe. Built only by the stand script.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:xveil/core/boot_session_clock.dart';
import 'package:xveil/core/continuous_elapsed_clock.dart';

const offsets = [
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
void require(bool condition, String description) {
  if (!condition) throw StateError(description);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  var status = 'FAIL';
  try {
    final first = readContinuousUptime();
    require(first != null, 'native continuous uptime unavailable');
    final elapsed = startContinuousElapsedClock();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final end = readContinuousUptime();
    require(
      end != null && end > first! && elapsed() > Duration.zero,
      'continuous time not advancing',
    );
    final boot = await discoverBootSessionClock();
    require(boot != null, 'boot witness unavailable');
    final clock = boot!;
    final path = await const MethodChannel(
      'xveil/clock_stand',
    ).invokeMethod<String>('scratch');
    require(path != null, 'scratch directory unavailable');
    final file = File('$path/stand-stamp.json');
    if (!await file.exists()) {
      final base = DateTime.utc(2026, 12, 9).millisecondsSinceEpoch;
      final stamps = <Map<String, Object>>[];
      for (final offset in offsets) {
        final stamp = BootElapsedStamp.observe(clock, base + offset * 1000);
        require(stamp != null, 'no elapsed stamp');
        stamps.add(stamp!.toJson());
      }
      await file.writeAsString(jsonEncode(stamps), flush: true);
      status = 'RECORD PASS ${stamps.length}';
    } else {
      final data = jsonDecode(await file.readAsString());
      require(
        data is List && data.length == offsets.length,
        'bad scratch data',
      );
      for (final row in data as List) {
        final stamp = BootElapsedStamp.parse(row);
        require(stamp != null, 'bad elapsed stamp');
        final age = stamp!.age(clock, stamp.calendarStampMs);
        require(
          age != null && age > Duration.zero && age < const Duration(hours: 1),
          'elapsed restart age invalid',
        );
        require(
          stamp.age(clock, stamp.calendarStampMs + 1) == null,
          'different stamp accepted',
        );
      }
      status = 'VERIFY PASS ${data.length}';
    }
  } catch (error) {
    status = 'FAIL $error';
  }
  const version = String.fromEnvironment('XVEIL_VERSION', defaultValue: 'dev');
  debugPrint('XVEIL_CLOCK_SOURCE_VERSION: $version');
  debugPrint('XVEIL_CLOCK_PLATFORM: $status');
  runApp(
    MaterialApp(
      home: Scaffold(body: Center(child: Text(status))),
    ),
  );
}
