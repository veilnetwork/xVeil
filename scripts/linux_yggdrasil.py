"""Install the locked Yggdrasil worker beside the native Linux runner."""
from pathlib import Path
import sys
import tempfile

from macos_yggdrasil import NAME, build_locked, uplink

TARGETS = {"x64": ("x86_64-unknown-linux-gnu", 62),
           "arm64": ("aarch64-unknown-linux-gnu", 183)}
NOTICE = NAME + "-LICENSE.txt"


def check_elf(path: Path, machine: int):
    if path.is_symlink() or not path.is_file():
        raise ValueError("Missing or linked Linux executable")
    with path.open("rb") as stream:
        header = stream.read(20)
    if (len(header) != 20 or header[:7] != b"\x7fELF\x02\x01\x01"
            or int.from_bytes(header[16:18], "little") not in (2, 3)
            or int.from_bytes(header[18:20], "little") != machine):
        raise ValueError("Unexpected Linux executable format or architecture")


def stage(bundle: Path, arch: str, profile: str, configured: bool):
    if configured != bool(uplink()):
        raise ValueError("Flutter and Linux mesh build settings differ")
    if bundle.is_symlink() or not bundle.is_dir():
        raise ValueError("Missing or linked Linux bundle")
    worker = bundle / NAME
    notice = bundle / NOTICE
    if not configured:
        worker.unlink(missing_ok=True)
        notice.unlink(missing_ok=True)
        return
    triple, machine = TARGETS[arch]
    check_elf(bundle / "xveil", machine)
    binary, license_text = build_locked(
        triple, profile, ["cargo", "build", "--locked", "--bin", NAME, "--target", triple]
    )
    check_elf(binary, machine)
    with tempfile.TemporaryDirectory(dir=bundle) as scratch:
        staged = Path(scratch) / NAME
        staged.write_bytes(binary.read_bytes())
        staged.chmod(0o755)
        text = Path(scratch) / NOTICE
        text.write_text(license_text, encoding="utf-8")
        text.replace(notice)
        staged.replace(worker)
    if worker.read_bytes() != binary.read_bytes():
        raise RuntimeError("The installed worker differs from the locked build")


if __name__ == "__main__":
    _, directory, target, mode, enabled = sys.argv
    stage(Path(directory), target, mode, enabled == "1")
