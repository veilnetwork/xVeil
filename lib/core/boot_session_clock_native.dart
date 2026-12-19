import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:ffi/ffi.dart';

import 'boot_elapsed_stamp.dart';
import 'continuous_elapsed_clock.dart';

export 'boot_elapsed_stamp.dart';

final _uuidPattern = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);
bool _bootUuid(String value) =>
    _uuidPattern.hasMatch(value) &&
    value.replaceAll('-', '').contains(RegExp(r'[1-9a-fA-F]'));

String? _procBootUuid() {
  try {
    final file = File('/proc/sys/kernel/random/boot_id').openSync();
    try {
      final value = utf8.decode(file.readSync(80)).trim();
      return _bootUuid(value) ? value.toLowerCase() : null;
    } finally {
      file.closeSync();
    }
  } catch (_) {
    return null;
  }
}

String? _darwinBootUuid() {
  final call = DynamicLibrary.process()
      .lookupFunction<
        Int32 Function(
          Pointer<Utf8>,
          Pointer<Void>,
          Pointer<Size>,
          Pointer<Void>,
          Size,
        ),
        int Function(
          Pointer<Utf8>,
          Pointer<Void>,
          Pointer<Size>,
          Pointer<Void>,
          int,
        )
      >('sysctlbyname');
  final name = 'kern.bootsessionuuid'.toNativeUtf8();
  final value = calloc<Uint8>(80);
  final size = calloc<Size>();
  try {
    size.value = 80;
    if (call(name, value.cast(), size, nullptr, 0) != 0 ||
        size.value < 36 ||
        size.value > 80) {
      return null;
    }
    final bytes = value.asTypedList(size.value);
    final end = bytes.indexOf(0);
    final uuid = utf8.decode(end < 0 ? bytes : bytes.sublist(0, end));
    return _bootUuid(uuid) ? uuid.toLowerCase() : null;
  } finally {
    malloc.free(name);
    calloc.free(value);
    calloc.free(size);
  }
}

String? _windowsBootUuid() {
  if (Abi.current() == Abi.windowsIA32) return null;
  // Optional read-only OS evidence. This information class is internal to
  // Windows, so reject an unavailable or unexpected result. Never substitute
  // a wall-derived last-boot timestamp for the boot identifier.
  final query = DynamicLibrary.open('ntdll.dll')
      .lookupFunction<
        Int32 Function(Int32, Pointer<Void>, Uint32, Pointer<Uint32>),
        int Function(int, Pointer<Void>, int, Pointer<Uint32>)
      >('NtQuerySystemInformation');
  final result = calloc<Uint8>(64);
  final length = calloc<Uint32>();
  try {
    if (query(90, result.cast(), 64, length) != 0 ||
        length.value < 16 ||
        length.value > 64) {
      return null;
    }
    final guid = result.asTypedList(16);
    if (guid.every((byte) => byte == 0)) return null;
    return guid.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  } finally {
    calloc.free(result);
    calloc.free(length);
  }
}

String? _nativeBootMarker() {
  if (Platform.isMacOS || Platform.isIOS) {
    final uuid = _darwinBootUuid();
    return uuid == null ? null : 'darwin:$uuid';
  }
  if (Platform.isLinux || Platform.isAndroid) {
    final uuid = _procBootUuid();
    return uuid == null ? null : 'linux:$uuid';
  }
  if (Platform.isWindows) {
    final uuid = _windowsBootUuid();
    return uuid == null ? null : 'windows:$uuid';
  }
  return null;
}

BootSessionClock? _clockForBootMarker(String? marker) {
  if (marker == null) return null;
  final hash = crypto.sha256
      .convert(utf8.encode('xveil/local-boot/v1:$marker'))
      .toString();
  final clock = BootSessionClock(hash, readContinuousUptime);
  return clock.read() == null ? null : clock;
}

/// Direct local OS evidence without a Flutter/platform-channel wait. Storage
/// append admission must stay synchronous: an optional clock probe cannot
/// insert a gap before the existing ordered write lane.
BootSessionClock? discoverNativeBootSessionClockSync() {
  try {
    return _clockForBootMarker(_nativeBootMarker());
  } catch (_) {
    return null;
  }
}

/// The platform marker is hashed in a domain separate from identities. There
/// is no network request, no global installation identifier on the wire, and
/// no inference from a calendar clock when the OS evidence is unavailable.
Future<BootSessionClock?> discoverNativeBootSessionClock({
  Future<String?> Function()? androidFallback,
}) async {
  try {
    var marker = _nativeBootMarker();
    if (marker == null && Platform.isAndroid && androidFallback != null) {
      // An optional GUI bridge supplies the local BOOT_COUNT evidence.
      // A headless executable never depends on Flutter.
      final value = await androidFallback().timeout(const Duration(seconds: 1));
      if (value != null &&
          RegExp(r'^[0-9a-f-]{36}:[0-9]{1,10}$').hasMatch(value) &&
          _bootUuid(value.split(':').first)) {
        marker = 'android:$value';
      }
    }
    return _clockForBootMarker(marker);
  } catch (_) {
    return null;
  }
}
