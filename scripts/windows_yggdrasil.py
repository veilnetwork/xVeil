"""Stage the pinned worker beside the Flutter Windows runner."""
from pathlib import Path
import runpy
import sys
import tempfile

from macos_yggdrasil import NAME, build_locked, uplink

TARGETS = {"x64": "x86_64-pc-windows-msvc", "arm64": "aarch64-pc-windows-msvc"}
WORKER = NAME + ".exe"
NOTICE = NAME + "-LICENSE.txt"
pe_machine = runpy.run_path(str(Path(__file__).with_name("check-windows-bundle.py")))["pe_machine"]


def stage(runner: Path, arch: str, profile: str, configured: bool):
    if configured != bool(uplink()):
        raise ValueError("Flutter and Windows mesh build settings differ")
    if not runner.is_dir() or runner.is_symlink():
        raise ValueError("Missing or linked Windows runner directory")
    worker = runner / WORKER
    notice = runner / NOTICE
    if not configured:
        worker.unlink(missing_ok=True)
        notice.unlink(missing_ok=True)
        return
    triple = TARGETS[arch]
    if pe_machine(runner / "xveil.exe")[0] != arch:
        raise ValueError("Wrong Windows runner architecture")
    binary, license_text = build_locked(
        triple, profile, ["cargo", "build", "--locked", "--bin", NAME, "--target", triple]
    )
    binary = binary.with_suffix(".exe")
    if binary.is_symlink() or pe_machine(binary)[0] != arch:
        raise ValueError("Wrong Windows worker architecture")
    with tempfile.TemporaryDirectory(dir=runner) as scratch:
        staged = Path(scratch) / WORKER
        staged.write_bytes(binary.read_bytes())
        text = Path(scratch) / NOTICE
        text.write_text(license_text, encoding="utf-8")
        text.replace(notice)
        staged.replace(worker)
    if worker.read_bytes() != binary.read_bytes():
        raise RuntimeError("The installed worker differs from the locked build")


if __name__ == "__main__":
    _, directory, target, mode, enabled = sys.argv
    stage(Path(directory), target, mode, enabled == "1")
