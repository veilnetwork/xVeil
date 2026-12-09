import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart' show MethodChannel;

import 'continuous_elapsed_clock.dart';

/// Local-only evidence that two process lifetimes share the same OS boot.
/// It is not an absolute time authority and must never be sent to a peer.
class BootSessionClock {
  BootSessionClock(this.marker, this._read);
  final String marker;
  final ContinuousUptimeReader _read;
  Duration? _last;
  bool _unavailable = false;

  Duration? read() {
    if (_unavailable) return null;
    try {
      final now = _read();
      if (now == null || now.isNegative || (_last != null && now < _last!)) {
        _unavailable = true;
        return null;
      }
      return _last = now;
    } catch (_) {
      _unavailable = true;
      return null;
    }
  }
}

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

/// The platform marker is hashed in a domain separate from identities. There
/// is no network request, no global installation identifier on the wire, and
/// no inference from a calendar clock when the OS evidence is unavailable.
Future<BootSessionClock?> discoverBootSessionClock() async {
  try {
    String? marker;
    if (Platform.isMacOS || Platform.isIOS) {
      final uuid = _darwinBootUuid();
      if (uuid != null) marker = 'darwin:$uuid';
    } else if (Platform.isLinux || Platform.isAndroid) {
      final uuid = _procBootUuid();
      if (uuid != null) marker = 'linux:$uuid';
      if (marker == null && Platform.isAndroid) {
        // Android can hide the proc boot UUID from ordinary applications.
        // The fallback pairs BOOT_COUNT with a non-backed-up installation nonce.
        final value = await const MethodChannel(
          'xveil/boot_clock',
        ).invokeMethod<String>('marker').timeout(const Duration(seconds: 1));
        if (value != null &&
            RegExp(r'^[0-9a-f-]{36}:[0-9]{1,10}$').hasMatch(value) &&
            _bootUuid(value.split(':').first)) {
          marker = 'android:$value';
        }
      }
    } else if (Platform.isWindows) {
      final uuid = _windowsBootUuid();
      if (uuid != null) marker = 'windows:$uuid';
    }
    if (marker == null) return null;
    final hash = crypto.sha256
        .convert(utf8.encode('xveil/local-boot/v1:$marker'))
        .toString();
    final clock = BootSessionClock(hash, readContinuousUptime);
    return clock.read() == null ? null : clock;
  } catch (_) {
    return null;
  }
}

/// A local stored upper bound for a grant. The calendar expiry is part of
/// its identity; a mismatching boot or grant cannot acquire this bound.
class BootRelativeDeadline {
  const BootRelativeDeadline({
    required this.marker,
    required this.observedUs,
    required this.deadlineUs,
    required this.calendarExpiryMs,
  });
  final String marker;
  final int observedUs;
  final int deadlineUs;
  final int calendarExpiryMs;

  static BootRelativeDeadline? observe(
    BootSessionClock? boot,
    int calendarExpiryMs,
    Duration remaining,
  ) {
    final now = boot?.read();
    if (boot == null || now == null || remaining.isNegative) return null;
    final observed = now.inMicroseconds;
    final interval = remaining.inMicroseconds;
    if (observed < 0 || interval > 0x7fffffffffffffff - observed) return null;
    return BootRelativeDeadline(
      marker: boot.marker,
      observedUs: observed,
      deadlineUs: observed + interval,
      calendarExpiryMs: calendarExpiryMs,
    );
  }

  Duration? remaining(BootSessionClock? boot, int calendarExpiry) {
    if (boot == null ||
        boot.marker != marker ||
        calendarExpiry != calendarExpiryMs) {
      return null;
    }
    final now = boot.read()?.inMicroseconds;
    if (now == null || now < observedUs) return null;
    return Duration(microseconds: deadlineUs > now ? deadlineUs - now : 0);
  }

  Map<String, Object> toJson() => {
    'boot': marker,
    'at': observedUs,
    'until': deadlineUs,
    'exp': calendarExpiryMs,
  };

  static BootRelativeDeadline? parse(Object? raw) {
    if (raw is! Map ||
        raw['boot'] is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(raw['boot'] as String) ||
        raw['at'] is! int ||
        raw['until'] is! int ||
        raw['exp'] is! int) {
      return null;
    }
    final at = raw['at'] as int, until = raw['until'] as int;
    final expiry = raw['exp'] as int;
    if (at < 0 || until < at || expiry <= 0 || expiry > 8640000000000000) {
      return null;
    }
    return BootRelativeDeadline(
      marker: raw['boot'] as String,
      observedUs: at,
      deadlineUs: until,
      calendarExpiryMs: expiry,
    );
  }
}
