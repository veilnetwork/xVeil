import 'dart:async';
import 'dart:collection';
import 'dart:developer' as developer;
import 'dart:io' as io;

/// Diagnostic logging that is COMPILED OUT of release builds.
///
/// xVeil's diagnostics embed node-id prefixes, message ids, byte counts and
/// timestamps — precisely the metadata an anonymity / deniability tool must
/// never emit somewhere an adversary can read it (Android `logcat`, a captured
/// stdout, a crash-report pipe). `dart.vm.product` is a compile-time `true` in
/// release, so the branch below is dead-code-eliminated by the AOT
/// compiler: nothing prints. The message is a thunk, so the (often
/// node-id-bearing) string is not even constructed in a release build.
///
/// Works uniformly across isolates: each isolate evaluates the same const
/// [kDebugMode], so a worker isolate's diagnostics are silenced in release too —
/// unlike the `debugPrint = noop` trick, which is isolate-local and would miss
/// the storage worker.
/// Compile-time opt-in for a DIAGNOSTIC release build
/// (`--dart-define=XVEIL_RELEASE_LOG=true`): keeps the release AOT/sandbox
/// properties while restoring the trace. Distribution builds never set it, so
/// their logging stays dead-code-eliminated exactly as before.
const _releaseDiagnosticLog = bool.fromEnvironment('XVEIL_RELEASE_LOG');
const _productMode = bool.fromEnvironment('dart.vm.product');

/// Compile-time gate for diagnostics that need a timer or other setup.
const devLogEnabled = !_productMode || _releaseDiagnosticLog;

/// True in a debug build — the same value as Flutter's `kDebugMode`, computed
/// from the same two compile-time constants, WITHOUT importing Flutter.
///
/// It exists because the headless daemon is a Flutter-free AOT binary: one
/// `package:flutter/foundation.dart` import anywhere it reaches stops it
/// building at all, and `kDebugMode` is a tempting thing to reach for in code
/// the daemon shares with the app. Reach for this instead.
const kXVeilDebugBuild =
    !bool.fromEnvironment('dart.vm.product') &&
    !bool.fromEnvironment('dart.vm.profile');

/// Bounded in-RAM tail of recent [devLog] lines, readable through the debug
/// hook (`/dev_log`) so a stand driver can see the diagnostic trace without a
/// VM-service attach (developer.log is invisible to nohup/logcat capture).
/// Isolate-local (the hook reads the MAIN isolate's buffer); same compile-time
/// gate as the log itself, so release builds keep emitting nothing and the
/// buffer stays empty. RAM-only by design — never persisted.
const int _devLogRingCapacity = 4000;
final ListQueue<String> _devLogRing = ListQueue<String>();
int _devLogDropped = 0;
int _devLogSeq = 0;

/// Echo [devLog] to stdout as well, for a host with no debugger and no debug
/// hook — the headless daemon.
///
/// Read INSIDE the compile-time gate below, never outside it. In a release
/// build that whole branch is dead-code-eliminated, so this variable is not
/// consulted, the thunk is not called, and no node-id-bearing string is
/// constructed: the anonymity property the gate exists for is unchanged, and
/// this cannot be flipped on in a distribution build.
///
/// It exists because the daemon could see none of its own diagnostics. Its app
/// log went to `developer.log`, which the file's own comment already notes is
/// invisible to a captured stdout; the ring buffer was filled but the daemon
/// exposes no `/dev_log` hook to read it. And the documented escape hatch —
/// "a DIAGNOSTIC release build with `--dart-define=XVEIL_RELEASE_LOG=true`" —
/// cannot be built for this target at all: `dart build cli` is the only command
/// that handles its native build hooks, and it takes no `--define`.
///
/// So a daemon whose whole purpose is unattended bots and server integrations
/// had no way to answer "why did that not send", in any build.
/// Resolved once: an environment lookup per logged line would be a map probe
/// on a path that runs thousands of times a minute on a busy node.
final bool _echoToStdout =
    !_productMode && io.Platform.environment['XVEIL_LOG_STDOUT'] == '1';

/// An optional diagnostic sink must not interrupt the operation it describes.
/// A detached Windows GUI has no usable console; a daemon's log collector can
/// also close its pipe during a write. Observe both the immediate write and
/// the IOSink's asynchronous failure, and retire just this sink on either.
class DiagnosticStdoutEcho {
  DiagnosticStdoutEcho(this._open);

  final io.IOSink Function() _open;
  io.IOSink? _sink;
  bool _retired = false;

  void write(String line) {
    if (_retired) return;
    try {
      var sink = _sink;
      if (sink == null) {
        sink = _open();
        _sink = sink;
        unawaited(
          sink.done.then<void>(
            (_) => _retired = true,
            onError: (Object _, StackTrace _) => _retired = true,
          ),
        );
      }
      sink.writeln(line);
    } catch (_) {
      _retired = true;
    }
  }
}

final _stdoutEcho = DiagnosticStdoutEcho(() => io.stdout);

/// The file a debug build writes its log to, opened once and appended to.
///
/// A person hitting a crash cannot send a log that was never written down.
/// `developer.log` needs a debugger attached, the stdout echo needs a console —
/// which a GUI process on Windows does not have — and the ring buffer dies with
/// the process, which is precisely the moment its contents were wanted. So a
/// build that logs at all also writes the log where the person can find it
/// without being told anything but "the folder you started it from".
///
/// INSIDE the same compile-time gate as [devLog] itself: a distribution build
/// evaluates none of this, opens no file, and pays nothing. The anonymity
/// argument is unchanged — these lines carry node ids, and the build that
/// emits them is the one somebody asked for.
///
/// One asynchronous writer appends and flushes each line. Storage latency
/// must not delay call signaling, timers or UI on the emitting isolate.
io.RandomAccessFile? _logFileHandle;
bool _logFileTried = false;
Future<void>? _logFileDrain;
final _pendingLogLines = ListQueue<String>();
const _pendingLogLineLimit = 512;
int _logFileGeneration = 0;
int _activeLogFileGeneration = 0;

/// Bytes above which the file is started over on the next launch.
///
/// Rotation rather than a cap: the newest run is the one being asked about,
/// and an old log that stops the new one from being written would be the worst
/// of both.
const int _logFileRotateAbove = 16 * 1024 * 1024;

/// Where the log went, for the line the app prints at startup so nobody has to
/// guess. Null until [_openLogFile] has run.
String? devLogFilePath;

/// Where the logs go, in preference order.
///
/// Beside the application that is running, which is the one place a person can
/// describe over a chat window. `resolvedExecutable` and not the working
/// directory: a shortcut, a file manager and a terminal all disagree about the
/// latter. The temp directory is the fallback for an install under Program
/// Files or on a read-only mount — a log somewhere is worth more than a
/// permission error. A macOS bundle is sealed code: its logs sit BESIDE the
/// .app, never in Contents/MacOS, where a write invalidates the signature.
List<String> _logDirCandidates() {
  final override = devLogDirectoryOverride;
  if (override != null) return <String>[override];
  return devLogDirectoriesForExecutable(
    executable: io.Platform.resolvedExecutable,
    temporaryDirectory: io.Directory.systemTemp.path,
    macOS: io.Platform.isMacOS,
  );
}

/// Platform default without opening a sink, also used by packaging checks.
List<String> devLogDirectoriesForExecutable({
  required String executable,
  required String temporaryDirectory,
  required bool macOS,
}) {
  var directory = io.File(executable).parent;
  String name(io.Directory dir) =>
      dir.path.replaceAll(r'\', '/').split('/').last;
  final contents = directory.parent;
  final bundle = contents.parent;
  if (macOS &&
      name(directory) == 'MacOS' &&
      name(contents) == 'Contents' &&
      name(bundle).toLowerCase().endsWith('.app')) {
    directory = bundle.parent;
  }
  return <String>[directory.path, temporaryDirectory];
}

/// Where the log goes instead, for tests and stands.
///
/// The default answer is "beside the application", which is right for the
/// app and wrong for a test suite: under `flutter test` the running binary is
/// `flutter_tester`, so the suite wrote its log INTO the Flutter SDK's cache
/// directory — and dozens of parallel test processes appended to one file
/// there, which then failed to decode as UTF-8. A shared folder nobody chose
/// is a bad place for a log even when it does decode.
///
/// Setting this reopens the file on the next line written. Drain queued lines
/// first if the previous destination is still needed.
String? _logDirectoryOverride;
String? get devLogDirectoryOverride => _logDirectoryOverride;
set devLogDirectoryOverride(String? dir) {
  _logDirectoryOverride = dir;
  _pendingLogLines.clear();
  _logFileGeneration++;
  devLogFilePath = null;
  if (_logFileHandle != null) _scheduleLogFileDrain();
}

/// The file the NODE writes its own log to, beside the app's.
///
/// Half of a crash report lives there: the node is a separate runtime with its
/// own view of transports and peers, and on a GUI process its stderr goes
/// nowhere a person can reach. Both files in one folder makes "send me what is
/// next to the exe" the whole instruction.
///
/// Null in a distribution build, which writes neither. Returns a PATH without
/// creating anything: the node opens it.
String? debugNodeLogPath() {
  if (_productMode && !_releaseDiagnosticLog) return null;
  for (final dir in _logDirCandidates()) {
    // A NAME THIS PROCESS OWNS, created exclusively.
    //
    // The probe used to be a fixed `.xveil-write-probe`, written with
    // `writeAsStringSync('')` and then deleted. Writing an empty string to a
    // name that already exists TRUNCATES it, and the delete then removes it:
    // asking whether a directory is writable destroyed whatever was at that
    // name, which this process had not created and knew nothing about
    // (report27 X23). A check does not get to do that.
    //
    // Unique per attempt as well as exclusive, so a probe left behind by a
    // crash cannot make a writable directory look unwritable for ever.
    final unique =
        '${io.pid}-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    final probe = io.File(
      '$dir${io.Platform.pathSeparator}.xveil-write-probe.$unique',
    );
    try {
      // Refuses if the name exists, so nothing that was already there is
      // touched — and what is deleted below is only ever what this line made.
      probe.createSync(exclusive: true);
      probe.deleteSync();
      return '$dir${io.Platform.pathSeparator}xveil-node-debug.log';
    } catch (_) {
      // Not writable — try the next.
    }
  }
  return null;
}

Future<io.RandomAccessFile?> _openLogFile() async {
  if (_logFileTried) return _logFileHandle;
  _logFileTried = true;
  for (final dir in _logDirCandidates()) {
    try {
      final file = io.File('$dir${io.Platform.pathSeparator}xveil-debug.log');
      if (await file.exists() && await file.length() > _logFileRotateAbove) {
        await file.delete();
      }
      final handle = await file.open(mode: io.FileMode.append);
      if (_activeLogFileGeneration == _logFileGeneration) {
        devLogFilePath = file.path;
      }
      _logFileHandle = handle;
      return handle;
    } catch (_) {
      // Program Files is not writable, a read-only mount, a sandbox: try the
      // next place rather than losing the log to a permission error.
    }
  }
  return null;
}

/// Consecutive write failures, and the point at which the sink gives up.
///
/// Reopening rather than giving up on the first one, because the first one is
/// LIKELY and temporary: on Windows a reader that opens the file without
/// sharing writes — which is what copying it with an ordinary tool does —
/// makes the next write throw. That is precisely the moment a person is
/// collecting the log to send it, and the old behaviour was to stop writing
/// for the rest of the session. Measured on the stand: eleven lines, then
/// silence through an unlock, a node start and everything after.
///
/// Bounded so a disk that is genuinely full does not turn every logged line
/// into an open/write/close storm.
int _logFileFailures = 0;
const int _logFileGiveUpAfter = 5;

Future<void> _closeLogFile() async {
  final handle = _logFileHandle;
  _logFileHandle = null;
  if (handle == null) return;
  try {
    await handle.close();
  } catch (_) {
    // A failed or already closed handle is no longer used.
  }
}

Future<void> _appendLogLine(String line) async {
  if (_logFileFailures >= _logFileGiveUpAfter) return;
  try {
    final handle = await _openLogFile();
    if (handle == null) return;
    await handle.writeString('$line\n');
    await handle.flush();
    _logFileFailures = 0;
  } catch (_) {
    // A disk that filled up or a handle that went away must not take the app
    // with it, and must not silence it either: drop the handle and let the
    // next line open a fresh one.
    _logFileFailures++;
    await _closeLogFile();
    _logFileTried = false;
  }
}

bool get _logFileWorkPending =>
    _activeLogFileGeneration != _logFileGeneration ||
    _pendingLogLines.isNotEmpty;

Future<void> _drainLogFile() async {
  while (_logFileWorkPending) {
    if (_activeLogFileGeneration != _logFileGeneration) {
      await _closeLogFile();
      _logFileTried = false;
      _logFileFailures = 0;
      _activeLogFileGeneration = _logFileGeneration;
      continue;
    }
    await _appendLogLine(_pendingLogLines.removeFirst());
  }
}

void _scheduleLogFileDrain() {
  _logFileDrain ??= Future<void>(_drainLogFile).whenComplete(() {
    _logFileDrain = null;
    if (_logFileWorkPending) _scheduleLogFileDrain();
  });
}

void _writeLogFile(String line) {
  // Tests must opt in. The default would write into the shared SDK cache
  // directory alongside flutter_tester.
  if (_logDirectoryOverride == null &&
      io.Platform.environment['FLUTTER_TEST'] == 'true') {
    return;
  }
  // Keep the newest pending evidence if the disk is slower than the producer.
  // The independent in-memory tail still has the complete recent sequence.
  if (_pendingLogLines.length == _pendingLogLineLimit) {
    _pendingLogLines.removeFirst();
  }
  _pendingLogLines.addLast(line);
  _scheduleLogFileDrain();
}

/// Wait for queued diagnostic file writes and their flushes during a stand
/// check or an orderly teardown.
Future<void> flushDevLogFile() async {
  while (_logFileDrain != null) {
    await _logFileDrain!;
  }
}

void devLog(String Function() message) {
  if (devLogEnabled) {
    final line = message();
    developer.log(line, name: 'xVeil');
    _devLogSeq++;
    // One stamp for both sinks. The echo carried no time at first, which made
    // it useless for the first question anyone asks a diagnostic log — how
    // OFTEN — while the ring right beside it had the answer.
    final stamped = '${DateTime.now().toIso8601String()} #$_devLogSeq $line';
    if (_echoToStdout) {
      _stdoutEcho.write('xVeil: $stamped');
    }
    // ANDROID HAS NOWHERE ELSE TO PUT IT.
    //
    // `developer.log` reaches a VM service nobody is attached to; the log file
    // lands in the app's private directory, which a release-signed APK does
    // not let `run-as` read; and the debug hook that serves the ring is
    // compiled out of every release build. So a diagnostic build on a phone
    // produced a node log (the Rust side logs to logcat itself) and not one
    // line of the app's own reasoning — which is the half that says WHY the
    // node it just started was stopped again.
    //
    // `print` is what reaches logcat, under the `flutter` tag. Only in the
    // builds that already opted into the trace: a distribution build does not
    // reach this function at all.
    if (io.Platform.isAndroid) {
      // ignore: avoid_print
      print('xVeil: $stamped');
    }
    _writeLogFile(stamped);
    _devLogRing.addLast(stamped);
    if (_devLogRing.length > _devLogRingCapacity) {
      _devLogRing.removeFirst();
      _devLogDropped++;
    }
  }
}

/// Snapshot of the newest [limit] buffered lines (oldest first), plus how many
/// older lines were dropped by the ring. Debug-hook consumer only.
({List<String> lines, int dropped, int total}) devLogSnapshot({
  int limit = 500,
}) {
  final all = _devLogRing.toList(growable: false);
  final start = all.length > limit ? all.length - limit : 0;
  return (
    lines: all.sublist(start),
    dropped: _devLogDropped + start,
    total: _devLogSeq,
  );
}
