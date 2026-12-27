"""Build the pinned, isolated Yggdrasil worker for the selected macOS app."""
from __future__ import annotations

import base64
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / "tool/yggdrasil_ng"
NAME = "xveil-yggdrasil"
KEY = "XVEIL_YGG_UPLINK"
ARCHS = {"arm64": "aarch64-apple-darwin", "x86_64": "x86_64-apple-darwin"}


def uplink() -> str:
    value = os.environ.get(KEY, "")
    if not value or value == "auto":
        return value
    match = re.fullmatch(r"([0-9.]+):([1-9][0-9]{0,4})#([0-9a-f]{64})", value)
    if not match or int(match[2]) > 65535 or not int(match[3], 16):
        raise ValueError(f"{KEY} requires IPv4:port#64-lowercase-hex-public-key")
    ip = ipaddress.IPv4Address(match[1])
    if ip.is_unspecified or ip.is_multicast or ip == ipaddress.IPv4Address("255.255.255.255"):
        raise ValueError(f"{KEY} requires a unicast neighbour")
    return value


def check_config(config: Path, expected: str) -> None:
    # A previous Flutter build can have a different define. Never quietly
    # package a system-only app with a worker, or drop a configured worker.
    values = []
    for line in config.read_text().splitlines():
        if line.startswith("DART_DEFINES="):
            for token in line.partition("=")[2].split(","):
                value = base64.b64decode(token, validate=True).decode()
                if value.startswith(KEY + "="):
                    values.append(value.partition("=")[2])
    if values != ([expected] if expected else []):
        raise ValueError(f"Rebuild Flutter with the same {KEY} as the bundler")


def compile_worker(arch: str, profile: str) -> tuple[Path, str]:
    triple = ARCHS[arch]
    command = ["cargo", "build", "--locked", "--bin", NAME, "--target", triple]
    return build_locked(triple, profile, command)


def build_locked(triple: str, profile: str, command: list[str]) -> tuple[Path, str]:
    """Build the same pinned worker for the selected desktop or mobile ABI."""
    base = Path(os.environ.get("CARGO_TARGET_DIR") or ROOT / "build").absolute()
    target = base / ("xveil-ng-bundle-" + hashlib.sha256(os.fsencode(WORK)).hexdigest()[:16])
    if profile == "release":
        command.append("--release")
    disk = Path("/Volumes/cfb")
    if disk in target.parents or disk in target.resolve().parents:
        if not disk.is_mount() or disk.stat().st_dev == Path("/").stat().st_dev:
            raise RuntimeError("External Rust target volume unavailable")
        sys.path.insert(0, str(ROOT / "tool"))
        from stand_build import guarded_build
        if base != disk / "target":
            # Parent builds can put all their caches inside a checkout-specific directory.
            # The mount guard only accepts immediate children of the external target.
            target = disk / "target" / (target.name + "-" + hashlib.sha256(os.fsencode(base)).hexdigest()[:12])
        target.mkdir(exist_ok=True)
        guarded_build(WORK, target, command)
    else:
        subprocess.run(command, cwd=WORK, check=True,
                       env=dict(os.environ, CARGO_TARGET_DIR=str(target)))
    metadata = json.loads(subprocess.check_output(
        ["cargo", "metadata", "--locked", "--offline", "--format-version", "1",
         "--filter-platform", triple], cwd=WORK, env=dict(os.environ, CARGO_TARGET_DIR=str(target))))
    notices = []
    for name in ("ironwood", "yggdrasil"):
        package, = [pkg for pkg in metadata["packages"] if pkg["name"] == name]
        source = package["source"] or ""
        url = "https://github.com/Revertron/Yggdrasil-ng"
        pin = source.partition("#")[2]
        if not re.fullmatch("[0-9a-f]{40}", pin) or source != f"git+{url}.git?rev={pin}#{pin}":
            raise ValueError("Unexpected Yggdrasil dependency source")
        root = Path(package["manifest_path"]).parents[2]
        head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip()
        if head != pin or subprocess.run(["git", "diff", "--quiet", "HEAD"], cwd=root).returncode:
            raise ValueError("Yggdrasil dependency differs from the locked revision")
        notices.append(f"{name} {package['version']} (MPL-2.0)\nSource: {url}/tree/{pin}")
    notices.append((root / "LICENSE").read_text())
    return target / triple / profile / NAME, "\n\n".join(notices)


def stage(app: Path, profile: str, config: Path) -> None:
    expected = uplink()
    check_config(config, expected)
    contents = app.resolve(strict=True) / "Contents"
    worker = contents / "Helpers" / NAME
    notice = contents / "Resources" / "Yggdrasil-LICENSE.txt"
    for path in (worker, notice):
        if path.resolve() != path or not contents.is_dir():
            raise ValueError("Unsafe worker staging path")
    if not expected:
        # A previous build in the same Products directory may have opted in.
        worker.unlink(missing_ok=True)
        notice.unlink(missing_ok=True)
        return
    arches = subprocess.check_output(["lipo", "-archs", contents / "MacOS/xveil"],
                                     text=True).split()
    if not arches or not set(arches) <= ARCHS.keys():
        raise ValueError("Unsupported macOS architecture")
    os.environ.setdefault("MACOSX_DEPLOYMENT_TARGET", "11.0")
    os.environ["CARGO_PROFILE_RELEASE_STRIP"] = "none"
    os.environ["CARGO_PROFILE_DEV_DEBUG"] = "0"
    os.environ["CARGO_PROFILE_DEV_INCREMENTAL"] = "false"
    os.environ.setdefault("CARGO_BUILD_RUSTFLAGS",
                          f"--remap-path-prefix={Path.home()}=/build")
    worker.parent.mkdir(exist_ok=True)
    notice.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=worker.parent) as tmp:
        slices = []
        for arch in arches:
            binary, license_text = compile_worker(arch, profile)
            copy = Path(tmp) / arch
            shutil.copyfile(binary, copy)
            slices.append(copy)
        out = Path(tmp) / NAME
        subprocess.run(["lipo", "-create", *slices, "-output", out], check=True)
        for arch in arches:
            subprocess.run(["lipo", out, "-verify_arch", arch], check=True)
        out.chmod(0o755)
        notice.write_text(license_text)
        out.replace(worker)


def verify(app: Path) -> None:
    contents = app.resolve(strict=True) / "Contents"
    worker = contents / "Helpers" / NAME
    if not uplink():
        if worker.exists() or worker.is_symlink():
            raise ValueError("Unexpected embedded worker in a system-only app")
        return
    notice = contents / "Resources/Yggdrasil-LICENSE.txt"
    if (worker.resolve(strict=True) != worker or not os.access(worker, os.X_OK)
            or not notice.is_file() or notice.is_symlink()):
        raise ValueError("Missing worker or licence in the macOS app")
    subprocess.run(["codesign", "--verify", "--strict", worker], check=True)
    for arch in subprocess.check_output(["lipo", "-archs", contents / "MacOS/xveil"],
                                        text=True).split():
        subprocess.run(["lipo", worker, "-verify_arch", arch], check=True)


def sign(app: Path, profile: str, identity: str) -> None:
    worker = app / "Contents" / "Helpers" / NAME
    if not uplink() and not worker.exists():
        return
    if not uplink() or worker.is_symlink() or not os.access(worker, os.X_OK):
        raise ValueError("Unexpected or missing Yggdrasil executable")
    command = ["codesign", "--force", "--sign", identity]
    if profile == "release":
        command.extend(["--entitlements", ROOT / "macos/Runner/Yggdrasil.entitlements"])
    subprocess.run([*command, worker], check=True)
    verify(app)


if __name__ == "__main__":
    if sys.argv[1:] == ["--uplink"]:
        print(uplink())
    elif len(sys.argv) == 5 and sys.argv[1] == "--sign" and sys.argv[3] in ("debug", "release"):
        sign(Path(sys.argv[2]), sys.argv[3], sys.argv[4])
    elif len(sys.argv) == 3 and sys.argv[2] in ("debug", "release"):
        stage(Path(sys.argv[1]), sys.argv[2], ROOT / "macos/Flutter/ephemeral/Flutter-Generated.xcconfig")
    else:
        sys.exit("usage: macos_yggdrasil.py APP debug|release")
