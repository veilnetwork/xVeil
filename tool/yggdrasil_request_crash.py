"""Interrupt a disposable Flutter test process at a native commit boundary."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile


def run():
    lib = os.environ.get("HIDDEN_VOLUME_FFI_DYLIB")
    if not lib or not Path(lib).is_file():
        raise SystemExit("Set HIDDEN_VOLUME_FFI_DYLIB to the native storage library")
    env = dict(os.environ, XVEIL_HV_DYLIB=lib)
    if sys.platform == "darwin":
        env["TMPDIR"] = "/private/tmp/"
    command = [
        "flutter", "test", "--no-pub", *sys.argv[1:],
        "test/e2e/yggdrasil_request_crash.dart",
    ]
    for phase in ("before", "after"):
        with tempfile.TemporaryDirectory(dir=env.get("TMPDIR")) as root:
            env.update(XV_REQUEST_CRASH_DIR=root, XV_REQUEST_CRASH_PHASE=phase)
            writer = subprocess.run(
                command, env=env, timeout=120, text=True,
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            )
            marker = Path(root) / "boundary"
            if writer.returncode == 0 or not marker.is_file() or marker.read_text() != phase:
                print(writer.stdout)
                raise SystemExit(f"Writer did not stop {phase} commit")
            print(f"Reopening after interruption {phase} commit", flush=True)
            env["XV_REQUEST_CRASH_PHASE"] = "read"
            subprocess.run(command, env=env, check=True, timeout=120)


if __name__ == "__main__":
    run()
