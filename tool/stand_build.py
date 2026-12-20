"""Keep Rust stand builds on the external volume throughout compilation."""

import os
import signal
import subprocess
from pathlib import Path


def guarded_build(work, target, command):
    disk = Path("/Volumes/cfb")
    device = disk.stat().st_dev

    def check():
        if (
            not disk.is_mount()
            or device == Path("/").stat().st_dev
            or disk.stat().st_dev != device
        ):
            raise RuntimeError("External Rust target volume unavailable")
        if target.resolve().parent != disk / "target" or target.stat().st_dev != device:
            raise RuntimeError("Wrong target filesystem")

    check()
    with subprocess.Popen(
        command,
        cwd=work,
        env=dict(os.environ, CARGO_TARGET_DIR=str(target)),
        start_new_session=True,
    ) as process:
        try:
            while process.poll() is None:
                check()
                try:
                    process.wait(timeout=0.5)
                except subprocess.TimeoutExpired:
                    continue
            if process.returncode:
                raise RuntimeError("Fixture build failed")
            check()
        except BaseException:
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGKILL)
            raise
