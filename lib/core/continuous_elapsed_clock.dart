import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

typedef ContinuousUptimeReader = Duration? Function();

final class _TimespecLong extends Struct {
  @Long()
  external int seconds;

  @Long()
  external int nanoseconds;
}

/// System-wide monotonic time including suspend, where a supported API is
/// available. The origin is deliberately opaque: never treat this as UTC or
/// serialize it as a timestamp. A read failure is not a wall-clock fallback.
final ContinuousUptimeReader? _nativeReader = _resolveContinuousReader();

ContinuousUptimeReader? _resolveContinuousReader() {
  try {
    if (Platform.isMacOS || Platform.isIOS) {
      // Darwin's CLOCK_MONOTONIC_RAW is the continuous Mach clock expressed
      // in nanoseconds (not the suspend-excluding mach_absolute_time).
      final read = DynamicLibrary.process()
          .lookupFunction<Uint64 Function(Int32), int Function(int)>(
            'clock_gettime_nsec_np',
            isLeaf: true,
          );
      return () {
        final nanos = read(4);
        return nanos <= 0 ? null : Duration(microseconds: nanos ~/ 1000);
      };
    }
    if (Platform.isWindows) {
      if (Abi.current() == Abi.windowsIA32) return null;
      final kernel = DynamicLibrary.open('kernel32.dll');
      // Prefer the precise sleep-inclusive interrupt clock. Some Windows
      // installations cannot resolve or call it from Dart FFI even though
      // GetTickCount64 is available. Probe once before choosing a source.
      try {
        final read = kernel
            .lookupFunction<
              Void Function(Pointer<Uint64>),
              void Function(Pointer<Uint64>)
            >('QueryInterruptTimePrecise', isLeaf: true);
        Duration? precise() {
          final result = calloc<Uint64>();
          try {
            read(result);
            final ticks = result.value;
            return ticks <= 0 ? null : Duration(microseconds: ticks ~/ 10);
          } finally {
            calloc.free(result);
          }
        }

        if (precise() != null) return precise;
      } catch (_) {
        // Continue to the other documented sleep-inclusive boot clock.
      }
      // The coarser API is also monotonic across calendar adjustments and
      // is the same source the native Veil suspend detector uses. Select it
      // for the process lifetime, never mix the two counters mid-interval.
      final ticks = kernel.lookupFunction<Uint64 Function(), int Function()>(
        'GetTickCount64',
        isLeaf: true,
      );
      return () {
        final milliseconds = ticks();
        return milliseconds <= 0 ? null : Duration(milliseconds: milliseconds);
      };
    }
    if (Platform.isLinux || Platform.isAndroid) {
      // Linux LP64 and Android's NDK clock_gettime ABI use two C longs
      // (including Android arm/ia32, where time_t is still a 32-bit long).
      // Do not guess the time64 layout of other 32-bit Linux libcs.
      const supported = {
        Abi.linuxX64,
        Abi.linuxArm64,
        Abi.linuxRiscv64,
        Abi.androidArm,
        Abi.androidIA32,
        Abi.androidArm64,
        Abi.androidX64,
        Abi.androidRiscv64,
      };
      if (!supported.contains(Abi.current())) return null;
      final read = DynamicLibrary.process()
          .lookupFunction<
            Int32 Function(Int32, Pointer<_TimespecLong>),
            int Function(int, Pointer<_TimespecLong>)
          >('clock_gettime', isLeaf: true);
      return () {
        final ts = calloc<_TimespecLong>();
        try {
          if (read(7, ts) != 0) return null; // Linux CLOCK_BOOTTIME.
          final sec = ts.ref.seconds;
          final ns = ts.ref.nanoseconds;
          if (sec < 0 || sec > 8640000000 || ns < 0 || ns >= 1000000000) {
            return null;
          }
          return Duration(
            microseconds: sec * Duration.microsecondsPerSecond + ns ~/ 1000,
          );
        } finally {
          calloc.free(ts);
        }
      };
    }
  } catch (_) {
    // Older OS, unavailable symbol, or unsupported ABI. Local intervals
    // remain monotonic through the ordinary process stopwatch.
  }
  return null;
}

/// Read the opaque continuous uptime, for diagnostics and local elapsed
/// clocks only. Null means that no compatible native source is established.
Duration? readContinuousUptime() {
  try {
    return _nativeReader?.call();
  } catch (_) {
    return null;
  }
}

/// A process-relative elapsed clock using continuous system time where
/// supported. If native evidence disappears or regresses, switch once to
/// a stopwatch anchored at the last valid observation, not another clock
/// origin. Wall-clock corrections are never used to bridge that gap.
///
/// The injectable readers are for deterministic suspend/failure tests.
Duration Function() startContinuousElapsedClock({
  ContinuousUptimeReader? native,
  Duration Function()? fallback,
}) {
  final stopwatch = Stopwatch()..start();
  final readFallback = fallback ?? (() => stopwatch.elapsed);
  final readNative = native ?? readContinuousUptime;
  Duration? safeNative() {
    try {
      final reading = readNative();
      return reading == null || reading.isNegative ? null : reading;
    } catch (_) {
      return null;
    }
  }

  final origin = safeNative();
  var lastNative = origin;
  var lastFallback = readFallback();
  var elapsed = Duration.zero;
  var continuous = origin != null;

  return () {
    final fallbackNow = readFallback();
    final source = continuous ? safeNative() : null;
    if (continuous &&
        source != null &&
        lastNative != null &&
        source >= lastNative!) {
      final candidate = source - origin!;
      if (candidate > elapsed) elapsed = candidate;
      lastNative = source;
    } else {
      continuous = false;
      final delta = fallbackNow - lastFallback;
      if (!delta.isNegative) elapsed += delta;
    }
    lastFallback = fallbackNow;
    return elapsed;
  };
}
