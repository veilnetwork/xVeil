// The process's descriptor ceiling, raised before any node boots.
///
/// MEASURED, not guessed. One embedded identity costs about 76-99 descriptors
/// (epoll/kqueue pairs for its runtimes, unix sockets for admin and IPC, its
/// container and log files, its network sockets) and about 24 threads. A probe
/// booting three identities in one process failed on the THIRD one under a 256
/// ceiling, identically at 232, 240 and 248:
///
///   connect failed: I/O error: Too many open files (os error 24)
///   connect failed: failed to create tokio runtime: Too many open files
///
/// and passed unchanged at 512, 1024 and 4096. So how many identities a device
/// can hold online is decided by RLIMIT_NOFILE, not by anything in the session
/// planner. See `test/native/boot_budget_probe.dart` for the probe.
///
/// macOS has raised this in its runner since the first such report. Android and
/// Linux never did: an app process inherits its ceiling (zygote's on Android,
/// the session's on Linux), so the same roster that works on a Mac fails there
/// with an errno the user cannot act on.
///
/// This lives in Dart rather than in each runner because it is the one place
/// every desktop and mobile host reaches before a node exists, and because
/// `android.system.Os` exposes no `getrlimit`/`setrlimit` at all — a Kotlin
/// version of this cannot be written against the public SDK.
library;

import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart' show calloc;

/// The `RLIMIT_NOFILE` resource id, which is NOT the same number everywhere.
///
/// Read out of the SDK headers rather than recalled:
///   Darwin  `sys/resource.h`        `#define RLIMIT_NOFILE 8`
///   Linux/Android `asm-generic/resource.h` `#define RLIMIT_NOFILE 7`
///
/// On Linux/Android 8 is `RLIMIT_MEMLOCK`. Passing 8 there would silently raise
/// the locked-memory limit and leave the descriptor ceiling untouched — the
/// exact failure this file exists to prevent, dressed as a fix. Hence the
/// explicit branch and a test for both sides.
int rlimitNoFileFor({required bool isDarwin}) => isDarwin ? 8 : 7;

int get _rlimitNoFile =>
    rlimitNoFileFor(isDarwin: Platform.isMacOS || Platform.isIOS);

/// `struct rlimit { rlim_t rlim_cur; rlim_t rlim_max; }`.
///
/// `rlim_t` follows the platform's `unsigned long`: 8 bytes in an LP64 ABI,
/// 4 in an ILP32 one (32-bit Android and 32-bit Linux). Sizing it from the
/// pointer width is what keeps a 32-bit phone from having its two fields read
/// as one.
final class _RLimit extends ffi.Struct {
  @ffi.UintPtr()
  external int cur;
  @ffi.UintPtr()
  external int max;
}

typedef _GetRLimitNative = ffi.Int32 Function(ffi.Int32, ffi.Pointer<_RLimit>);
typedef _GetRLimit = int Function(int, ffi.Pointer<_RLimit>);
typedef _SetRLimitNative =
    ffi.Int32 Function(ffi.Int32, ffi.Pointer<_RLimit>);
typedef _SetRLimit = int Function(int, ffi.Pointer<_RLimit>);

/// The ceiling now in force, or null where it cannot be read (Windows, or a
/// libc that does not export the symbols).
int? currentDescriptorLimit() => _read()?.cur;

int _targetFor(int hardLimit) {
  // Bounded by the HARD limit and never lowered: an unprivileged process may
  // raise its soft limit, not its hard one, and a host that already allows
  // more must keep what it has.
  const target = 4096;
  return hardLimit < target ? hardLimit : target;
}

({int cur, int max})? _read() {
  if (Platform.isWindows) return null;
  final pointer = calloc<_RLimit>();
  try {
    final libc = ffi.DynamicLibrary.process();
    final get = libc.lookupFunction<_GetRLimitNative, _GetRLimit>('getrlimit');
    if (get(_rlimitNoFile, pointer) != 0) return null;
    return (cur: pointer.ref.cur, max: pointer.ref.max);
  } catch (_) {
    return null;
  } finally {
    calloc.free(pointer);
  }
}

/// Raises the soft ceiling towards 4096 — about 48 identities at the measured
/// cost — and returns the ceiling in force afterwards.
///
/// A refusal is not fatal and is not reported as one: nodes still boot under
/// the inherited limit, just for fewer identities, and the transport's own
/// refusal is explained by `describeDescriptorExhaustion`.
int? raiseDescriptorLimitForNodes() {
  if (Platform.isWindows) return null;
  final pointer = calloc<_RLimit>();
  try {
    final libc = ffi.DynamicLibrary.process();
    final get = libc.lookupFunction<_GetRLimitNative, _GetRLimit>('getrlimit');
    final set = libc.lookupFunction<_SetRLimitNative, _SetRLimit>('setrlimit');
    if (get(_rlimitNoFile, pointer) != 0) return null;
    final target = _targetFor(pointer.ref.max);
    if (pointer.ref.cur < target) {
      pointer.ref.cur = target;
      if (set(_rlimitNoFile, pointer) != 0) {
        // Refused (a sandbox, or a hard limit below the soft one). Report what
        // is actually in force rather than what was asked for.
        if (get(_rlimitNoFile, pointer) != 0) return null;
      }
    }
    return pointer.ref.cur;
  } catch (_) {
    return null;
  } finally {
    calloc.free(pointer);
  }
}