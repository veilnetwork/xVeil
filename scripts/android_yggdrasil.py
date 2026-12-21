"""Stage Android PIE workers outside the source tree and verify packaged bytes."""

from __future__ import annotations

from pathlib import Path
import shutil
import zipfile

from macos_yggdrasil import NAME, build_locked, uplink

WORKER = "libxveil_yggdrasil.so"
NOTICE = "Yggdrasil-LICENSE.txt"
TRIPLES = {
    "arm64-v8a": "aarch64-linux-android",
    "armeabi-v7a": "armv7-linux-androideabi",
    "x86_64": "x86_64-linux-android",
}


def stage(directory: Path, abis, profile: str):
    if not uplink() or not abis or profile not in ("debug", "release"):
        raise ValueError("Missing neighbour, Android ABI or build profile")
    directory.mkdir(parents=True, exist_ok=False)
    for abi in abis:
        binary, notice = build_locked(TRIPLES[abi], profile, [
            "cargo", "ndk", "--target", abi, "--platform", "24", "--",
            "build", "--locked", "--bin", NAME,
        ])
        dest = directory / "jniLibs" / abi / WORKER
        dest.parent.mkdir(parents=True)
        shutil.copyfile(binary, dest)
    (directory / "assets").mkdir()
    (directory / "assets" / NOTICE).write_text(notice, encoding="utf-8")


def verify(apk: Path, directory: Path | None, abis):
    expected = {}
    if directory is not None:
        for abi in abis:
            expected[f"lib/{abi}/{WORKER}"] = directory / "jniLibs" / abi / WORKER
        expected[f"assets/{NOTICE}"] = directory / "assets" / NOTICE
    with zipfile.ZipFile(apk) as bundle:
        actual = [path for path in bundle.namelist()
                  if Path(path).name in (WORKER, NOTICE)]
        if sorted(actual) != sorted(expected):
            raise ValueError(f"Unexpected Android mesh contents in {apk.name}")
        for path, source in expected.items():
            if not source.stat().st_size or bundle.read(path) != source.read_bytes():
                raise ValueError(f"Wrong Android mesh payload: {path}")


if __name__ == "__main__":
    import os
    import sys

    os.environ.update(CARGO_PROFILE_RELEASE_STRIP="symbols",
                      CARGO_PROFILE_DEV_STRIP="symbols",
                      CARGO_PROFILE_DEV_DEBUG="0", CARGO_PROFILE_DEV_INCREMENTAL="false")
    stage(Path(sys.argv[1]), sys.argv[3:], sys.argv[2])
