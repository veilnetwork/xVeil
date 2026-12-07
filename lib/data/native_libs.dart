import 'dart:ffi';
import 'dart:io';

/// Platform file name for a native lib base (`veilclient_ffi` ->
/// `libveilclient_ffi.dylib` / `.so` / `veilclient_ffi.dll`).
String nativeLibFileName(String base) {
  if (Platform.isWindows) return '$base.dll';
  if (Platform.isMacOS || Platform.isIOS) return 'lib$base.dylib';
  return 'lib$base.so';
}

/// Candidate paths to try, in priority order:
///   1. an explicit env override (dev / CI) — ABSOLUTE paths only,
///   2. locations inside a packaged app (next to the executable, the macOS
///      `.app` Frameworks dir, a Linux bundle `lib/` dir),
///   3. the dev artifact produced by `scripts/build-native.sh`, DEBUG ONLY.
///
/// ## Why (3) is debug-only and (1) must be absolute
///
/// Both used to apply in every build mode, and both were relative to the
/// process's working directory: `third_party/veil/target/debug/libveil…`
/// resolves against wherever the app happened to be started from. If the
/// packaged library is missing or fails to open — a partial install, a
/// quarantined bundle — the next candidate was a path an attacker controls by
/// choosing the directory the app launches in, and dlopen runs its
/// constructors. No privilege is needed for that, and nothing is logged.
///
/// The env override stays, because setting another process's environment
/// already implies control that dwarfs this, and operators need it. It is
/// required to be ABSOLUTE so it cannot itself be a CWD-relative path — that
/// would reintroduce the same class through the door left open for operators.
List<String> nativeLibCandidates(
  String base, {
  String? envVar,
  String? devSubdir,
  // Defaults to the build mode. Explicit so a test running under a debug VM
  // can still assert what a RELEASE build offers — a test that branched on the
  // ambient mode asserted the debug arm and silently vouched for nothing.
  bool? allowDevPaths,
}) {
  final file = nativeLibFileName(base);
  final out = <String>[];
  if (envVar != null) {
    final e = Platform.environment[envVar];
    if (e != null && e.isNotEmpty && isAbsoluteLibPath(e)) out.add(e);
  }
  try {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    out.add('$exeDir/$file'); // Windows / Linux: next to the exe
    out.add('$exeDir/../Frameworks/$file'); // macOS .app bundle
    out.add('$exeDir/lib/$file'); // Linux app bundle with executable at root
    out.add('$exeDir/../lib/$file'); // standalone bundle: bin/ + sibling lib/
  } catch (_) {
    // resolvedExecutable can be unavailable in some hosts; skip.
  }
  // Relative to the CWD by construction — see the doc above. Release builds
  // resolve the library from the bundle or not at all.
  if (devSubdir != null && (allowDevPaths ?? nativeLibDevPathsEnabled)) {
    out.add('$devSubdir/$file');
  }
  return out;
}

/// Whether CWD-relative dev artifacts may be dlopen'd.
///
/// True only in a debug/JIT build. Deliberately NOT `kDebugMode`: this file is
/// reachable from the headless daemon, which must not link Flutter at all
/// (`headless_is_flutter_free_test`). The assert trick is the Flutter-free
/// equivalent — asserts are compiled out of release AOT.
final bool nativeLibDevPathsEnabled = () {
  var debug = false;
  assert(() {
    debug = true;
    return true;
  }());
  return debug;
}();

/// The library path named by [envVar], or null when it is unset, empty,
/// RELATIVE, or absent from disk.
///
/// The one validated door for an env-named library, and it exists because
/// there was a second, unvalidated one (audit X-17). The worker isolates in
/// `veil_stack.dart` read `VEIL_FFI_DYLIB` and opened it themselves, checking
/// only that the file existed — so the ONE rule this file declares, that an
/// operator override must be absolute, held everywhere except the two places
/// that bypassed the loader. A relative path resolves against whatever
/// directory the app was started from, and `dlopen` runs the library's
/// constructors before a single symbol is looked up.
///
/// Rejecting means falling back to the ordinary lookup, not failing: an
/// override we will not honour is not a reason to refuse to start.
/// [environment] is for tests, which cannot set a real one.
String? envLibPath(String envVar, {Map<String, String>? environment}) {
  final path = (environment ?? Platform.environment)[envVar];
  if (path == null || path.isEmpty) return null;
  if (!isAbsoluteLibPath(path)) return null;
  if (!File(path).existsSync()) return null;
  return path;
}

/// [envLibPath] opened, or null when there is nothing valid to open.
///
/// Exists so a caller outside this file never has to hold a library path and
/// decide for itself whether the path is safe — deciding for itself is what
/// went wrong.
DynamicLibrary? openEnvLib(String envVar, {Map<String, String>? environment}) {
  final path = envLibPath(envVar, environment: environment);
  return path == null ? null : DynamicLibrary.open(path);
}

/// Whether [path] is absolute on this platform.
///
/// Windows counts a drive prefix (`C:\…`) and a UNC path (`\\host\share`);
/// a bare leading separator is a drive-relative path there, not an absolute
/// one, so it does not qualify.
bool isAbsoluteLibPath(String path) {
  if (path.isEmpty) return false;
  if (Platform.isWindows) {
    if (path.startsWith(r'\\')) return true;
    return path.length >= 3 &&
        path[1] == ':' &&
        (path[2] == '\\' || path[2] == '/');
  }
  return path.startsWith('/');
}

/// Ensures [base]'s symbols are resolvable for the rest of the process.
///
/// - iOS: Apple forbids third-party dylibs, so the Rust staticlib is linked
///   straight INTO the app image by the plugin podspec (`-force_load`). The
///   symbols already live in the process; there is no file to dlopen, so we
///   just confirm availability.
/// - Android: the per-ABI `.so` ships inside the APK's native-lib dir. It is
///   not auto-loaded, so dlopen it by soname (the dynamic linker resolves it
///   from the app's lib dir); the plugin bindings then use the same image.
/// - Desktop (macOS/Linux/Windows): dlopen the first existing candidate path
///   so the plugin's `DynamicLibrary.process()` lookups resolve. Never throws.
bool loadNativeLib(String base, {String? envVar, String? devSubdir}) {
  if (Platform.isIOS) {
    // Statically linked into the Runner; nothing to load.
    return true;
  }
  if (Platform.isAndroid) {
    try {
      rememberNativeLib(base, DynamicLibrary.open(nativeLibFileName(base)));
      return true;
    } catch (_) {
      return false;
    }
  }
  for (final path in nativeLibCandidates(
    base,
    envVar: envVar,
    devSubdir: devSubdir,
  )) {
    if (!File(path).existsSync()) continue;
    try {
      rememberNativeLib(base, DynamicLibrary.open(path));
      return true;
    } catch (_) {
      // Try the next candidate.
    }
  }
  return false;
}

/// Handles this process has opened, by library base name.
///
/// The reason this exists is a platform difference that is invisible on the
/// machine most of this is written on: `dlopen` defaults to `RTLD_GLOBAL` on
/// macOS and to `RTLD_LOCAL` on glibc. So a library preloaded by
/// [loadNativeLib] joins the process-wide symbol table on macOS and does NOT
/// on Linux — and [processLibFor], which used to answer
/// `DynamicLibrary.process()` for every desktop, was therefore right on one
/// desktop and wrong on the other. Measured on the shipped 0.13.53 bundle:
/// the handle answers `providesSymbol('veil_abi_contract_hash')` true while
/// `DynamicLibrary.process()` answers false.
///
/// Remembering the handle is what makes the answer the same everywhere: the
/// thing a caller wants is the library that was loaded, not the scope it
/// happened to land in.
final Map<String, DynamicLibrary> _openedLibs = {};

/// Records [lib] as the handle for [base], so [processLibFor] returns it.
///
/// Public because two callers open a library by an explicit path of their own
/// (`ensureVeilClientLoaded(dylibPath:)`, `ensureHiddenVolumeLoaded(dylibPath:)`)
/// and a handle nobody recorded is a handle [processLibFor] cannot hand back.
void rememberNativeLib(String base, DynamicLibrary lib) {
  _openedLibs[base] = lib;
}

/// Forget every recorded handle. Tests only — a process cannot un-dlopen a
/// library, and this does not try to; it only clears what [processLibFor]
/// would answer with.
void debugResetNativeLibHandles() => _openedLibs.clear();

/// The `DynamicLibrary` to resolve [base]'s symbols against from app-side FFI
/// (e.g. the embedded-node bindings, which don't go through the plugin's own
/// loader). On Android `DynamicLibrary.open` returns a handle whose symbols are
/// NOT placed in the global (`process()`) scope, so callers must use THIS
/// handle. Windows DLL exports and Linux's local dlopen scope likewise require
/// their own handle, including in a fresh worker with no preload cache.
DynamicLibrary processLibFor(String base) {
  // The handle this process actually opened, when there is one. On Linux this
  // is the ONLY answer that works: the library is dlopen'd into a local scope
  // and `DynamicLibrary.process()` cannot see a symbol in it — which is how a
  // shipped Linux bundle refused its own veilclient library at startup, one
  // symbol before any call could be made through it.
  final opened = _openedLibs[base];
  if (opened != null) return opened;

  // A cold desktop caller (including a worker or test isolate) still needs
  // the same operator-selected library as the UI/plugin. On glibc an earlier
  // DynamicLibrary.open in another caller does not put its symbols in the
  // process image. Do not accidentally check that empty image instead of
  // the explicitly selected, absolute native artifact.
  if (base == 'veilclient_ffi' &&
      (Platform.isLinux || Platform.isWindows || Platform.isMacOS)) {
    final library = openEnvLib('VEIL_FFI_DYLIB');
    if (library != null) {
      rememberNativeLib(base, library);
      return library;
    }
  }

  if (Platform.isAndroid) {
    final lib = DynamicLibrary.open(nativeLibFileName(base));
    rememberNativeLib(base, lib);
    return lib;
  }

  if (Platform.isLinux || Platform.isWindows) {
    // Reached when nobody preloaded — the headless runtime and the worker
    // isolates both come this way. Windows preference workers also run before
    // the UI's node preload, and a parent's handle cache is isolate-local.
    // Same candidate order as [loadNativeLib], so
    // there is one set of rules about where a library may come from.
    for (final path in nativeLibCandidates(base)) {
      if (!File(path).existsSync()) continue;
      try {
        final lib = DynamicLibrary.open(path);
        rememberNativeLib(base, lib);
        return lib;
      } catch (_) {
        // Try the next candidate.
      }
    }
    if (Platform.isLinux) {
      try {
        final lib = DynamicLibrary.open(nativeLibFileName(base));
        rememberNativeLib(base, lib);
        return lib;
      } catch (_) {
        // Fall through: a host that linked the symbols in still resolves below.
      }
    }
    // Windows uses only the explicit bundle paths above. A bare DLL name can
    // search the working directory; a missing packaged DLL must not load one
    // supplied by whoever chose that directory.
  }

  return DynamicLibrary.process();
}
