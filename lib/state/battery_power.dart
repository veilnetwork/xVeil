import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

// Only observed while optional computations are enabled. Phones always
// qualify, even on a charger. Unknown desktop power status is not a warning.
final batteryPowerProvider = StreamProvider.autoDispose<bool>((ref) {
  if (Platform.isAndroid || Platform.isIOS) return Stream.value(true);
  final stream = StreamController<bool>();
  Timer? timer;
  Future<void> check() async {
    var battery = false;
    try {
      if (Platform.isMacOS) {
        battery =
            await const MethodChannel(
              'xveil/power',
            ).invokeMethod<bool>('onBattery') ??
            false;
      } else if (Platform.isWindows) {
        battery = _windowsBattery();
      } else if (Platform.isLinux) {
        battery = await linuxBattery(Directory('/sys/class/power_supply'));
      }
    } catch (_) {
      // The OS or sandbox may not expose a power source.
    }
    if (stream.isClosed) return;
    stream.add(battery);
    timer = Timer(const Duration(seconds: 30), check);
  }

  ref.onDispose(() {
    timer?.cancel();
    unawaited(stream.close());
  });
  unawaited(check());
  return stream.stream.distinct();
});

final _getSystemPowerStatus = DynamicLibrary.open('kernel32.dll')
    .lookupFunction<
      Int32 Function(Pointer<Uint8>),
      int Function(Pointer<Uint8>)
    >('GetSystemPowerStatus');

bool _windowsBattery() {
  // SYSTEM_POWER_STATUS is four bytes followed by two DWORDs.
  final data = calloc<Uint8>(12);
  try {
    return _getSystemPowerStatus(data) != 0 &&
        data[0] == 0 &&
        data[1] & 128 == 0;
  } finally {
    calloc.free(data);
  }
}

Future<bool> linuxBattery(Directory supplies, {bool strict = false}) async {
  await for (final entry in supplies.list()) {
    try {
      Future<String> read(String field) async =>
          (await File('${entry.path}/$field').readAsString()).trim();
      if (await read('type') != 'Battery') continue;
      if (await File('${entry.path}/scope').exists() &&
          await read('scope') == 'Device') {
        continue;
      }
      final status = await read('status');
      if (status == 'Discharging' ||
          (strict && status != 'Charging' && status != 'Full')) {
        return true;
      }
    } on FileSystemException {
      if (strict) return true;
      continue;
    }
  }
  return false;
}

/// Volunteering is opt-in and stops when the supply cannot be verified.
Future<bool> hasVolunteerPower() async {
  if (Platform.isWindows) {
    final data = calloc<Uint8>(12);
    try {
      return _getSystemPowerStatus(data) != 0 && data[0] == 1 && data[3] == 0;
    } finally {
      calloc.free(data);
    }
  }
  if (Platform.isLinux) {
    final supplies = Directory('/sys/class/power_supply');
    return await supplies.exists() &&
        !await linuxBattery(supplies, strict: true);
  }
  return await const MethodChannel(
        'xveil/power',
      ).invokeMethod<bool>('externalPower') ==
      true;
}
