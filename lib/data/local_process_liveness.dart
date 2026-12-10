import 'dart:io';

import '../core/posix_file_facts.dart' show posixProcessAlive;
import 'vpn/windows_process_probe.dart';

/// A read-only process-liveness observation. Null means the OS could not
/// establish a verdict. Calendar time and file timestamps cannot resolve
/// that uncertainty.
bool? localProcessAlive(int processId) {
  if (!Platform.isWindows) return posixProcessAlive(processId);
  return switch (const WindowsProcessProbe().read(processId)) {
    WindowsProcessState.running => true,
    WindowsProcessState.exited => false,
    WindowsProcessState.unknown => null,
  };
}
